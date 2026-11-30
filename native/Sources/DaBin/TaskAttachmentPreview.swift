import AppKit
import PDFKit
import SwiftUI

/// Task attachments stay fitted and passive inside the task's single scroll
/// surface. Reading a large image or PDF is an explicit, separate action.
@MainActor
struct TaskAttachmentPreview: View {
    let store: CaptureStore
    @ObservedObject var capture: Capture
    var height: CGFloat = 260
    var onOpenOriginal: (() -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.daBinAccent) private var accent
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @StateObject private var fullScreen = TaskMediaFullScreenPresenter()

    var body: some View {
        Group {
            if TaskMediaFullScreenPresenter.supports(capture),
               CapturePreviewFileReference.original(store: store, capture: capture) != nil {
                let media = DetailPreview(store: store, capture: capture, height: height, showsPDFPageControls: false)
                    // Task scrolling belongs to the outer page. PDFKit is interactive in the reader.
                    .allowsHitTesting(false)
                if workspaceStyle.usesRoundedSurfaces {
                    VStack(alignment: .trailing, spacing: 3) {
                        media
                        readerButton
                    }
                } else {
                    media.overlay(alignment: .bottomTrailing) { readerButton.padding(10) }
                }
            } else {
                DetailPreview(store: store, capture: capture, height: height,
                    onOpenOriginal: onOpenOriginal)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("task-attachment-preview")
        .background(TaskPreviewWindowAnchor(presenter: fullScreen)
            .frame(width: 0, height: 0).accessibilityHidden(true))
        .onChange(of: workspaceStyle) { _, style in fullScreen.appearance.workspaceStyle = style }
        .onDisappear { fullScreen.close(restoreFocus: false) }
    }
    private var readerButton: some View {
        Button {
            fullScreen.show(store: store, capture: capture,
                from: fullScreen.previewWindow, colorScheme: colorScheme,
                accent: accent, workspaceStyle: workspaceStyle, onOpenOriginal: onOpenOriginal)
        } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 34, height: 34)
                .background {
                    if workspaceStyle.usesRoundedSurfaces { DaBinBubbleSurface(tint: accent, role: .orb) }
                    else {
                        RoundedRectangle(cornerRadius: 9).fill(.regularMaterial)
                            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.line.opacity(0.6), lineWidth: 1))
                    }
                }
        }
        .buttonStyle(.plain).foregroundStyle(Palette.foreground)
        .accessibilityLabel("View full screen")
        .accessibilityIdentifier("task-preview-full-screen")
        .buddyHelp("View full screen")
    }
}

/// A nonactivating workspace need not be the app's key window. Keep its actual
/// host without publishing state or adding an input target over the preview.
@MainActor
struct TaskPreviewWindowAnchor: NSViewRepresentable {
    let presenter: TaskMediaFullScreenPresenter

    func makeNSView(context: Context) -> Marker {
        let view = Marker()
        view.presenter = presenter
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: Marker, context: Context) {
        view.presenter = presenter
        presenter.previewWindow = view.window
    }

    static func dismantleNSView(_ view: Marker, coordinator: ()) {
        view.presenter?.previewWindow = nil
        view.presenter = nil
    }

    final class Marker: NSView {
        weak var presenter: TaskMediaFullScreenPresenter?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            presenter?.previewWindow = window
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// A reader owns only the displayed attachment. It never modifies the task's
/// draft, workspace zoom, window size, or scroll position.
@MainActor
final class TaskMediaFullScreenPresenter: NSObject, ObservableObject, NSWindowDelegate {
    private(set) var window: NSWindow?
    fileprivate let appearance = TaskReaderAppearance()
    weak var previewWindow: NSWindow?
    private weak var returnWindow: NSWindow?
    private var displayObserver: NSObjectProtocol?
    private var restoresFocus = true

    static func supports(_ capture: Capture) -> Bool {
        capture.kind.supportsPreviewZoom
    }

    func show(store: CaptureStore, capture: Capture, from origin: NSWindow?,
              colorScheme: ColorScheme = .light, accent: Color = .accentColor,
              workspaceStyle: WorkspaceStyle = .classic, onOpenOriginal: (() -> Void)? = nil) {
        guard Self.supports(capture),
              let file = CapturePreviewFileReference.original(store: store, capture: capture) else { return }
        let screen = origin?.screen ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
            ?? NSScreen.main
        guard let screen else { return }
        appearance.workspaceStyle = workspaceStyle
        returnWindow = origin
        restoresFocus = true
        if let window {
            // The board may have moved displays while this reader was hidden
            // by app switching. A retry belongs to the current preview host.
            if window.frame != screen.frame { window.setFrame(screen.frame, display: true) }
            present(window)
            return
        }
        let reader = TaskMediaReaderWindow(contentRect: screen.frame, styleMask: [.borderless],
            backing: .buffered, defer: false)
        reader.isReleasedWhenClosed = false
        reader.delegate = self
        reader.title = capture.kind == .pdf ? "PDF · DaBin" : "Image · DaBin"
        reader.identifier = NSUserInterfaceItemIdentifier("dabin-task-media-full-screen")
        reader.level = .floating
        reader.hidesOnDeactivate = true
        reader.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        reader.backgroundColor = .windowBackgroundColor
        reader.contentView = NSHostingView(rootView: TaskMediaFullScreenContent(file: file,
            kind: capture.kind, aiFile: capture.aiWork?.path == nil ? nil : AIWorkConversationFile(store: store, item: capture),
            requiresSavedVerification: capture.aiWork?.path != nil,
            onClose: { [weak self] in self?.close() },
            onOpenOriginal: onOpenOriginal)
            .modifier(TaskReaderAppearanceModifier(appearance: appearance))
            .environment(\.daBinAccent, accent).tint(accent)
            .preferredColorScheme(colorScheme))
        window = reader
        displayObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.refitToAvailableScreen() }
            }
        present(reader)
    }

    private func present(_ reader: NSWindow) {
        // A button on our nonactivating panel can run while another app owns
        // focus. Ordering a normal window alone leaves it unable to take keys.
        NSApp.activate(ignoringOtherApps: true)
        reader.makeKeyAndOrderFront(nil)
    }

    func close(restoreFocus: Bool = true) {
        restoresFocus = restoreFocus
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        if let displayObserver { NotificationCenter.default.removeObserver(displayObserver) }
        displayObserver = nil
        closing.contentView = nil
        window = nil
        if restoresFocus, let returnWindow, returnWindow.isVisible { returnWindow.makeKeyAndOrderFront(nil) }
        returnWindow = nil
    }

    private func refitToAvailableScreen() {
        guard let window else { return }
        let screen = window.screen ?? returnWindow?.screen ?? NSScreen.main
        if let screen { window.setFrame(screen.frame, display: true) }
        else { close() }
    }
}

/// A reader has its own hosting view. Keep it in sync with the presenting
/// workspace without replacing its PDF or raster view as the style changes.
@MainActor
private final class TaskReaderAppearance: ObservableObject {
    @Published var workspaceStyle: WorkspaceStyle = .classic
}

@MainActor
private struct TaskReaderAppearanceModifier: ViewModifier {
    @ObservedObject var appearance: TaskReaderAppearance
    func body(content: Content) -> some View {
        content.environment(\.daBinWorkspaceStyle, appearance.workspaceStyle)
    }
}

@MainActor
private final class TaskMediaReaderWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { close() }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Escape still closes when PDFKit is the first responder. Command-W
        // closes this reader rather than the underlying task workspace.
        if event.keyCode == 53 || (event.modifierFlags.contains(.command)
            && event.charactersIgnoringModifiers?.lowercased() == "w") {
            close()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
struct TaskMediaFullScreenContent: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    let file: CapturePreviewFileReference
    let kind: CaptureKind
    var aiFile: AIWorkConversationFile? = nil
    var requiresSavedVerification = false
    let onClose: () -> Void
    var onOpenOriginal: (() -> Void)? = nil
    @State private var url: URL?
    @State private var resolved = false
    @State private var failureMessage: String?
    @State private var verifiedSnapshot: OutgoingFileSnapshot?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Label(kind == .pdf ? "PDF" : "Image", systemImage: kind == .pdf ? "doc.richtext" : "photo")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                if let onOpenOriginal {
                    Button { onClose(); onOpenOriginal() } label: { Label("Open original", systemImage: "arrow.up.forward.square") }
                        .readerButtonStyle(.bordered)
                        .accessibilityIdentifier("task-full-screen-open-original")
                }
                Button(action: onClose) { Label("Close", systemImage: "xmark") }
                    .readerButtonStyle(.bordered).keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("task-full-screen-close")
            }.padding(.horizontal, 20).padding(.vertical, 14)
            if workspaceStyle == .classic { Divider() }
            Group {
                if let url {
                    if kind == .pdf { FittedPDFPreview(url: url).padding(16) }
                    else {
                        TaskFullScreenImage(file: verifiedSnapshot.map {
                            CapturePreviewFileReference(root: $0.url.deletingLastPathComponent(), relativePath: $0.url.lastPathComponent)
                        } ?? file).padding(16)
                    }
                } else if resolved {
                    Label(failureMessage ?? "The saved file could not be opened. Use Open original to locate it.", systemImage: "doc.badge.ellipsis")
                        .font(.system(size: 14)).foregroundStyle(Palette.muted)
                        .padding(24).accessibilityElement(children: .ignore)
                        .accessibilityLabel(failureMessage ?? "The saved file could not be opened. Use Open original to locate it.")
                        .accessibilityIdentifier("task-full-screen-unavailable")
                } else { ProgressView().accessibilityLabel("Loading preview") }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Palette.background).foregroundStyle(Palette.foreground)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("task-full-screen-reader")
        .onExitCommand(perform: onClose)
        .task(id: file) {
            url = nil
            resolved = false
            failureMessage = nil
            verifiedSnapshot = nil
            var result = await CapturePreviewImageCache.shared.resolvedURL(for: file)
            guard !Task.isCancelled else { return }
            if requiresSavedVerification {
                guard let original = result, let aiFile else {
                    failureMessage = AIWorkFileRetention.unavailable.detail
                    resolved = true
                    return
                }
                do {
                    let snapshot = try await Task.detached(priority: .userInitiated) {
                        try OutgoingFileSnapshot.prepare(source: original, filename: aiFile.name, expected: aiFile.verification)
                    }.value
                    guard !Task.isCancelled else { return }
                    verifiedSnapshot = snapshot
                    result = snapshot.url
                } catch {
                    failureMessage = AIWorkFileRetention.unavailable.detail
                    resolved = true
                    return
                }
            }
            if kind == .pdf, let result {
                let readable = await Task.detached(priority: .userInitiated) {
                    autoreleasepool {
                        guard let document = PDFDocument(url: result) else { return false }
                        return !document.isLocked && document.pageCount > 0 && document.page(at: 0) != nil
                    }
                }.value
                guard !Task.isCancelled else { return }
                if !readable {
                    failureMessage = "This PDF is locked or could not be read. Open the original to view it in another app."
                    resolved = true
                    return
                }
            }
            url = result
            resolved = true
        }
    }
}

/// Decode for the actual display instead of allocating the original raster.
/// This uses the bounded, serial cache already shared by capture previews.
@MainActor
private struct TaskFullScreenImage: View {
    let file: CapturePreviewFileReference
    @Environment(\.displayScale) private var displayScale
    @State private var image: NSImage?
    @State private var failed = false

    var body: some View {
        GeometryReader { geometry in
            let pixels = max(1, min(CaptureImageResolution.maximumDecodePixels,
                Int(ceil(max(geometry.size.width, geometry.size.height) * displayScale))))
            let request = CapturePreviewImageRequest(file: file, maximumPixelSize: pixels,
                revision: "task-full-screen")
            Group {
                if let image { Image(nsImage: image).resizable().scaledToFit() }
                else if failed { Text("This image could not be previewed. You can open the original file.") }
                else { ProgressView().accessibilityLabel("Loading image") }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .task(id: request) {
                failed = false
                let decoded = await CapturePreviewImageCache.shared.image(for: request)
                guard !Task.isCancelled else { return }
                image = decoded.map { NSImage(cgImage: $0.image,
                    size: NSSize(width: $0.image.width, height: $0.image.height)) }
                failed = decoded == nil
            }
        }
        .accessibilityLabel("Full-screen image")
    }
}
