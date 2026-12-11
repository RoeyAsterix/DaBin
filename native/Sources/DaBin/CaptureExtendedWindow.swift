import AppKit
import SwiftUI

private final class CaptureExtendedNativeWindow: NSWindow {
    weak var zoom: CaptureZoomState?
    override func cancelOperation(_ sender: Any?) { performClose(sender) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let zoom, let command = WorkspaceInputPolicy.command(characters: event.charactersIgnoringModifiers ?? "",
                                                                 modifiers: event.modifierFlags) {
            switch command {
            case .zoomIn: zoom.zoomIn(); return true
            case .zoomOut: zoom.zoomOut(); return true
            case .resetZoom:
                if zoom.allowsMagnification { zoom.reset() }
                return true
            case .back, .forward: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// One reusable window. The originating detail view stays mounted, including
/// its scroll position; zoom is owned outside the tab content hierarchy.
@MainActor
final class CaptureExtendedWindowController: NSObject, NSWindowDelegate {
    let window: NSWindow
    private let state: AppState
    private let theme: ThemeSettings
    private weak var returnWindow: NSWindow?
    private var shutDown = false
    private var hasPositioned = false
    private var zoomStates: [UUID: (primaryID: UUID, state: CaptureZoomState)] = [:]
    private var recentCaptureIDs: [UUID] = []
    private(set) var captureID: UUID?
    private(set) var zoom: CaptureZoomState
    private var alertReceipts: [TaskTimerCompletion] = []
    var onReturn: (() -> Void)?

    init(state: AppState, theme: ThemeSettings) {
        self.state = state
        self.theme = theme
        zoom = CaptureZoomState(settings: state.workspaceZoom)
        window = CaptureExtendedNativeWindow(contentRect: CGRect(x: 0, y: 0, width: 980, height: 720),
            styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        super.init()
        window.title = "DaBin Extended View"
        window.minSize = CGSize(width: 480, height: 500)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.collectionBehavior = [.fullScreenAuxiliary]
        window.backgroundColor = .windowBackgroundColor
        window.level = .floating // Match the compact board so it cannot obscure this view.
        window.identifier = NSUserInterfaceItemIdentifier("dabin-extended-capture")
        (window as? CaptureExtendedNativeWindow)?.zoom = zoom
    }

    private func readingState(for primary: Capture, ownerID: UUID) -> CaptureZoomState {
        if let cached = zoomStates[ownerID], cached.primaryID == primary.id,
           cached.state.allowsMagnification == primary.kind.supportsPreviewZoom {
            zoom = cached.state
        } else {
            zoom = CaptureZoomState(settings: state.workspaceZoom, allowsMagnification: primary.kind.supportsPreviewZoom)
            zoomStates[ownerID] = (primary.id, zoom)
        }
        (window as? CaptureExtendedNativeWindow)?.zoom = zoom
        return zoom
    }

    func show(capture: Capture, draft: CaptureDraft) {
        guard !shutDown, state.store.captures.contains(where: { $0 === capture }) else { return }
        let primary = CaptureCardPreviewPolicy.primaryReadingCapture(store: state.store, capture: capture)
        _ = readingState(for: primary, ownerID: capture.id)
        recentCaptureIDs.removeAll { $0 == capture.id }
        recentCaptureIDs.append(capture.id)
        if recentCaptureIDs.count > 16 { zoomStates.removeValue(forKey: recentCaptureIDs.removeFirst()) }
        captureID = capture.id
        let hasList = !alertReceipts.isEmpty
        let content = CaptureExtendedScreen(state: state, capture: capture, draft: draft,
            theme: theme, zoomForPrimary: { [weak self, ownerID = capture.id, zoom] primary in
                guard let self, self.captureID == ownerID else { return zoom }
                return self.readingState(for: primary, ownerID: ownerID)
            }, onClose: { [weak self] in self?.window.performClose(nil) },
            onReminderList: hasList ? { [weak self] in self?.showReminderListContent() } : nil)
        window.contentView = NSHostingView(rootView: content)
        present()
    }

    func showCompletedReminders(_ receipts: [TaskTimerCompletion]) {
        guard !shutDown, !receipts.isEmpty else { return }
        alertReceipts = receipts
        if receipts.count == 1 {
            state.openExtendedCapture(receipts[0].taskID)
        } else { showReminderListContent(); present() }
    }

    private func showReminderListContent() {
        (window as? CaptureExtendedNativeWindow)?.zoom = nil
        captureID = nil
        window.contentView = NSHostingView(rootView: CompletedReminderList(state: state, receipts: alertReceipts,
            theme: theme, open: { [weak self] receipt in self?.state.openExtendedCapture(receipt.taskID) },
            close: { [weak self] in self?.window.performClose(nil) }))
    }

    private func present() {
        if !window.isVisible {
            returnWindow = NSApp.keyWindow
            let screen = returnWindow?.screen ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
            if let screen {
                let available = screen.visibleFrame.insetBy(dx: 16, dy: 16)
                if !hasPositioned {
                    let size = CGSize(width: min(980, available.width), height: min(720, available.height))
                    window.setFrame(CGRect(x: available.midX - size.width / 2, y: available.midY - size.height / 2,
                                           width: size.width, height: size.height), display: false)
                    hasPositioned = true
                } else {
                    // Keep the user's size/position; recover when its display disappears.
                    let target = NSScreen.screens.first { $0.visibleFrame.contains(window.frame.origin) }?.visibleFrame
                        ?? available
                    var frame = window.frame
                    frame.size.width = min(frame.width, target.width)
                    frame.size.height = min(frame.height, target.height)
                    frame.origin.x = max(target.minX, min(frame.minX, target.maxX - frame.width))
                    frame.origin.y = max(target.minY, min(frame.minY, target.maxY - frame.height))
                    window.setFrame(frame, display: false)
                }
            }
        }
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        state.persistDrafts()
        window.contentView = nil
        captureID = nil
        alertReceipts.removeAll()
        guard !shutDown else { return }
        if let returnWindow, returnWindow.isVisible { returnWindow.makeKeyAndOrderFront(nil) }
        else { onReturn?() }
    }

    func shutdown() {
        shutDown = true
        onReturn = nil
        window.close()
        window.contentView = nil
        zoomStates.removeAll()
        recentCaptureIDs.removeAll()
    }
}

@MainActor
struct CaptureExtendedScreen: View {
    @ObservedObject var state: AppState
    @ObservedObject var capture: Capture
    @ObservedObject var draft: CaptureDraft
    @ObservedObject var theme: ThemeSettings
    let zoomForPrimary: (Capture) -> CaptureZoomState
    let onClose: () -> Void
    var onReminderList: (() -> Void)? = nil
    @State private var selection: CaptureDetailSection = .comments

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                Button(action: onClose) { Label("Back", systemImage: "chevron.backward") }
                    .readerButtonStyle(.bordered).accessibilityLabel("Back to capture page")
                    .accessibilityIdentifier("extended-close")
                VStack(alignment: .leading, spacing: 4) {
                    Text(capture.title).daBinFont(17, weight: .semibold, design: .rounded).lineLimit(2)
                    Text(metadata).daBinFont(11).foregroundStyle(Palette.muted).lineLimit(2)
                        .accessibilityIdentifier("extended-capture-metadata").buddyHelp(metadata)
                }.frame(maxWidth: .infinity, alignment: .leading)
                if let onReminderList {
                    Button(action: onReminderList) { Image(systemName: "list.bullet").frame(width: 30, height: 30) }
                        .readerButtonStyle(.plain, iconOnly: true).accessibilityLabel("Completed reminders")
                        .buddyHelp("Return to completed reminders")
                }
            }.padding(14)
            if theme.workspaceStyle == .classic { Divider() }
            GeometryReader { geometry in
                let wide = geometry.size.width >= 820
                let layout = wide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                layout {
                    canvas.frame(maxWidth: .infinity, maxHeight: .infinity)
                    if theme.workspaceStyle == .classic { Divider() }
                    panel.frame(width: wide ? min(360, geometry.size.width * 0.34) : nil,
                                height: wide ? nil : min(310, max(190, geometry.size.height * 0.43)))
                }
            }
        }.background(Palette.background).foregroundStyle(Palette.foreground)
            .daBinBubbleMenuHost()
            .environment(\.daBinWorkspaceStyle, theme.workspaceStyle)
            .daBinTextSize(theme.textSize)
            .environment(\.daBinAccent, theme.accent).tint(theme.accent)
            .environment(\.daBinTooltipsEnabled, theme.showTooltips)
            .daBinMenuAppearance(theme).preferredColorScheme(theme.darkModeEnabled ? .dark : .light)
            .accessibilityElement(children: .contain).accessibilityIdentifier("extended-capture-view")
            .onExitCommand(perform: onClose)
            .onDisappear { state.persistDrafts() }
    }

    private var metadata: String {
        var parts = [captureReceiptText(capture, includeWeekday: true), captureTypeLabel(capture.kind)]
        if let source = capture.sourceApplicationName, !source.isEmpty { parts.append(source) }
        else if let source = capture.sourceURL, !source.isEmpty { parts.append(source) }
        else if let source = capture.sourceFilePath, !source.isEmpty { parts.append(source) }
        return parts.joined(separator: " · ")
    }

    private var canvas: some View {
        let primary = CaptureCardPreviewPolicy.primaryReadingCapture(store: state.store, capture: capture)
        let zoom = zoomForPrimary(primary)
        return VStack(spacing: 0) {
            if primary.kind.supportsPreviewZoom {
                CaptureZoomControls(zoom: zoom, contentKind: primary.kind).padding(.horizontal, 10).padding(.vertical, 8)
                if theme.workspaceStyle == .classic { Divider() }
            }
            ExtendedCaptureCanvas(store: state.store, capture: primary, zoom: zoom,
                textContentOverride: primary.id == capture.id && capture.kind == .task
                    ? DetailTaskReadingContent.text(capture: capture, draft: draft) : nil,
                onOpenOriginal: { state.openOriginal(primary) })
                .id(primary.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("extended-capture-canvas")
        }
    }

    private var panel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                CaptureDetailPanels(state: state, capture: capture, draft: draft, selection: $selection,
                    inlineComments: capture.isTask, compactComments: capture.isTask,
                    persistentCommentComposer: capture.isTask)
                if let message = draft.visibleMessage {
                    Text(message).daBinFont(12).foregroundStyle(draft.hasError ? Color.red : Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if draft.hasChanges {
                    Button("Save changes") { state.saveDetail(capture: capture, draft: draft) }
                        .readerButtonStyle(.borderedProminent).keyboardShortcut("s", modifiers: .command)
                }
            }.padding(14)
        }.accessibilityElement(children: .contain).accessibilityIdentifier("extended-capture-side-panel")
    }
}

@MainActor
private struct CompletedReminderList: View {
    @ObservedObject var state: AppState
    let receipts: [TaskTimerCompletion]
    @ObservedObject var theme: ThemeSettings
    let open: (TaskTimerCompletion) -> Void
    let close: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("\(receipts.count) completed reminders", systemImage: "alarm")
                    .daBinFont(21, weight: .semibold, design: .rounded)
                Spacer()
                Button("Close", action: close).readerButtonStyle(.automatic)
            }
            Text("Acknowledged. Open a capture to review it or set another reminder.")
                .daBinFont(13).foregroundStyle(Palette.muted)
            ScrollView {
                LazyVStack(alignment: theme.workspaceStyle.usesRoundedSurfaces ? .leading : .center, spacing: 10) {
                    ForEach(receipts) { receipt in
                        let capture = state.store.captures.first { $0.id == receipt.taskID }
                        let project = capture.flatMap { ExplorerQuery.project(of: $0, in: state.store.captures) }
                        let tint = project.map { ProjectColorChoice.color(for: state.workspace.projectColorHex(for: $0) ?? WorkspaceStore.defaultProjectColorHex) } ?? theme.accent
                        Button { open(receipt) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: receipt.reminderRevision == nil ? "timer" : "alarm")
                                    .daBinFont(20).foregroundStyle(theme.accent)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(capture?.title ?? receipt.title).daBinFont(15, weight: .medium).lineLimit(3)
                                    if let date = receipt.dueAt {
                                        Text(date.formatted(date: .abbreviated, time: .shortened))
                                            .daBinFont(12).foregroundStyle(Palette.muted)
                                    }
                                    if capture == nil { Text("Capture no longer available").daBinFont(12) }
                                }
                                if theme.workspaceStyle == .classic { Spacer() }
                                Image(systemName: "chevron.right").foregroundStyle(Palette.muted)
                            }.padding(theme.workspaceStyle.usesRoundedSurfaces ? 9 : 14)
                                .frame(maxWidth: theme.workspaceStyle.usesRoundedSurfaces ? nil : .infinity, alignment: .leading)
                                .background {
                                    if theme.workspaceStyle.usesRoundedSurfaces { DaBinBubbleSurface(tint: tint, role: .card) }
                                    else { RoundedRectangle(cornerRadius: 12).fill(Palette.soft) }
                                }
                                .contentShape(RoundedRectangle(cornerRadius: 12))
                        }.buttonStyle(.plain).disabled(capture == nil)
                            .accessibilityLabel("Open reminder: \(capture?.title ?? receipt.title)")
                    }
                }
            }
        }.padding(22).background(Palette.background).foregroundStyle(Palette.foreground)
            .environment(\.daBinWorkspaceStyle, theme.workspaceStyle)
            .daBinTextSize(theme.textSize)
            .environment(\.daBinAccent, theme.accent).daBinMenuAppearance(theme).preferredColorScheme(theme.darkModeEnabled ? .dark : .light)
            .accessibilityElement(children: .contain).accessibilityIdentifier("completed-reminder-list").onExitCommand(perform: close)
    }
}

private struct BubbleReaderButton: ButtonStyle {
    let iconOnly: Bool
    @Environment(\.daBinAccent) private var accent
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, iconOnly ? 0 : 9)
            .padding(.vertical, iconOnly ? 0 : 4)
            .background { DaBinBubbleSurface(tint: accent, role: iconOnly ? .orb : .control, pressed: configuration.isPressed) }
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
    }
}

private struct ReaderButtonAppearance<Classic: PrimitiveButtonStyle>: ViewModifier {
    let classic: Classic
    let iconOnly: Bool
    @Environment(\.daBinWorkspaceStyle) private var style

    func body(content: Content) -> some View {
        if style.usesRoundedSurfaces { content.buttonStyle(BubbleReaderButton(iconOnly: iconOnly)) }
        else { content.buttonStyle(classic) }
    }
}

extension View {
    func readerButtonStyle<Classic: PrimitiveButtonStyle>(_ classic: Classic, iconOnly: Bool = false) -> some View {
        modifier(ReaderButtonAppearance(classic: classic, iconOnly: iconOnly))
    }
}
