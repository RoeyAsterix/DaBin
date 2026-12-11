import AppKit
import ApplicationServices
import ImageIO
import PDFKit
import SwiftUI

@MainActor private final class ExtendedReminderClient: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .undetermined }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}

/// Uses only own-process accessibility actions and synthetic window-local
/// clicks in offscreen fixture windows. It never opens an external app.
@MainActor private struct ExtendedAXNode {
    let object: NSObject

    private func value(_ name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }

    private func attribute(_ name: String) -> Any? {
        let selector = NSSelectorFromString("accessibilityAttributeValue:")
        guard object.responds(to: selector),
              (value("accessibilityAttributeNames") as? [String])?.contains(name) == true else { return nil }
        return object.perform(selector, with: name as NSString)?.takeUnretainedValue()
    }

    var identifier: String? { (value("accessibilityIdentifier") as? String) ?? (attribute("AXIdentifier") as? String) }
    var label: String {
        [value("accessibilityLabel"), value("accessibilityTitle"), attribute("AXTitle"), attribute("AXDescription"),
         value("accessibilityValue"), attribute("AXValue")]
            .compactMap { ($0 as? String) ?? ($0 as? NSAttributedString)?.string }.first { !$0.isEmpty } ?? ""
    }
    var help: String {
        [value("accessibilityHelp"), attribute("AXHelp")].compactMap { $0 as? String }.first { !$0.isEmpty } ?? ""
    }
    var role: String { (value("accessibilityRole") as? String) ?? (attribute("AXRole") as? String) ?? "" }
    var frame: NSRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        guard object.responds(to: selector) else { return .zero }
        typealias Getter = @convention(c) (AnyObject, Selector) -> NSRect
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }
    func press() -> Bool {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard object.responds(to: selector) else { return false }
        typealias Action = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Action.self)(object, selector)
    }
    var children: [Any] {
        var result: [Any] = []
        for name in ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityContents"] {
            if let children = value(name) as? [Any] { result += children }
        }
        if let children = attribute("AXChildren") as? [Any] { result += children }
        if let view = object as? NSView { result += view.subviews }
        return result
    }
}

@main @MainActor private final class CaptureExtendedInteractionTests: NSObject, NSApplicationDelegate {
    private static var checks = 0
    private var result = 1

    static func main() {
        let application = NSApplication.shared
        let delegate = CaptureExtendedInteractionTests()
        application.setActivationPolicy(.accessory)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
        exit(Int32(delegate.result))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                try await Self.run()
                result = 0
            }
            catch {
                result = 1
                fputs("Detail preview interaction QA failed: \(error)\n", stderr)
            }
            if result == 0 { print("COMPLETE: CaptureExtendedInteractionTests finished every fixture and cleanup") }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }

    private static func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard value() else {
            throw NSError(domain: "CaptureExtendedInteractionTests", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    private static func nodes(_ view: NSView) -> [ExtendedAXNode] {
        view.layoutSubtreeIfNeeded()
        var seen = Set<ObjectIdentifier>()
        var result: [ExtendedAXNode] = []
        func visit(_ value: Any, depth: Int) {
            guard depth < 50, let object = value as? NSObject,
                  seen.insert(ObjectIdentifier(object)).inserted else { return }
            let node = ExtendedAXNode(object: object)
            result.append(node)
            node.children.forEach { visit($0, depth: depth + 1) }
        }
        visit(view, depth: 0)
        NSAccessibility.unignoredChildren(from: [view]).forEach { visit($0, depth: 0) }
        return result
    }

    private static func settle(_ view: NSView) async {
        for _ in 0..<6 {
            view.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(40))
        }
    }

    private static func pdfView(in view: NSView) -> PDFView? {
        if let pdf = view as? PDFView { return pdf }
        return view.subviews.lazy.compactMap { pdfView(in: $0) }.first
    }

    private static func find(_ view: NSView, id: String) async throws -> ExtendedAXNode {
        for _ in 0..<12 {
            if let node = nodes(view).first(where: { $0.identifier == id }) { return node }
            await settle(view)
        }
        throw NSError(domain: "CaptureExtendedInteractionTests", code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Missing native preview control \(id): \(nodes(view).map { $0.identifier ?? $0.label }.joined(separator: "; "))"])
    }

    private static func find(_ view: NSView, label: String) async throws -> ExtendedAXNode {
        for _ in 0..<12 {
            if let node = nodes(view).first(where: { $0.label == label }) { return node }
            await settle(view)
        }
        throw NSError(domain: "CaptureExtendedInteractionTests", code: 8,
            userInfo: [NSLocalizedDescriptionKey: "Missing native preview control \(label)"])
    }

    private static func withPreview(store: CaptureStore, capture: Capture, opener: (() -> Void)?,
                                    body: (NSView, NSWindow) async throws -> Void) async throws {
        let hosting = NSHostingView(rootView: DetailPreview(store: store, capture: capture, height: 220,
                                                            onOpenOriginal: opener)
            .frame(width: 360, height: 240))
        hosting.frame = NSRect(x: 0, y: 0, width: 360, height: 240)
        hosting.wantsLayer = true
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 360, height: 240),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        // SwiftUI materializes native accessibility only for an ordered window.
        // Render offscreen without makeKey, activation, or a global pointer event.
        window.orderFront(nil)
        await settle(hosting)
        // SwiftUI exposes virtual AX nodes lazily, after a client requests the
        // application hierarchy. Ask only this test process while the AppKit
        // run loop remains available to serve that own-process request.
        let accessibility = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
        }.value
        try expect(accessibility == .success,
                   "The offscreen fixture exposes its own native accessibility hierarchy")
        await settle(hosting)
        try expect(window.frame.maxX < 0 && !window.isKeyWindow && !NSApplication.shared.isActive,
                   "Preview fixtures stay offscreen, non-key and inactive")
        try await body(hosting, window)
    }

    private static func click(_ button: ExtendedAXNode, in window: NSWindow) throws {
        let screenPoint = NSPoint(x: button.frame.midX, y: button.frame.midY)
        let point = window.convertPoint(fromScreen: screenPoint)
        let timestamp = ProcessInfo.processInfo.systemUptime
        guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
            timestamp: timestamp, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1),
              let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [],
            timestamp: timestamp + 0.02, windowNumber: window.windowNumber, context: nil,
            eventNumber: 2, clickCount: 1, pressure: 0) else {
            throw NSError(domain: "CaptureExtendedInteractionTests", code: 9)
        }
        // Native NSButton tracking can consume the matching mouse-up while
        // mouseDown runs. Queue it only in this test process, for this window;
        // otherwise dispatch the unconsumed event directly to the same window.
        NSApplication.shared.postEvent(up, atStart: true)
        window.sendEvent(down)
        if let remaining = NSApplication.shared.nextEvent(matching: .leftMouseUp, until: Date(),
                                                          inMode: .default, dequeue: true) {
            try expect(remaining.windowNumber == window.windowNumber,
                       "The synthetic preview click belongs only to its own fixture window")
            window.sendEvent(remaining)
        }
    }


    private static func render(_ view: NSView, name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["DABIN_EXTENDED_QA_OUTPUT"] else { return }
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let root = URL(fileURLWithPath: directory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try bitmap.representation(using: .png, properties: [:])?.write(to: root.appendingPathComponent(name + ".png"))
    }

    private static func metadataWithoutComments(_ snapshot: CaptureSnapshot) throws -> Data {
        let encoded = try JSONEncoder().encode(snapshot)
        var object = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        for key in ["comment", "commentEntries", "updatedAt"] { object.removeValue(forKey: key) }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private static func narrowCommentPosting(_ host: NSView, window: NSWindow,
                                             capture: Capture, draft: CaptureDraft, root: URL) async throws {
        let before = try metadataWithoutComments(CaptureSnapshot(capture)), thread = capture.commentThread
        let node = try await find(host, id: "capture-comment-composer")
        let editor = (node.object as? NSTextView) ?? nodes(host).compactMap { $0.object as? NSTextView }
            .first { candidate in
                let frame = window.convertToScreen(candidate.convert(candidate.bounds, to: nil))
                return candidate.isEditable && !candidate.isHiddenOrHasHiddenAncestor && frame.intersects(node.frame)
            }
        guard let editor else { throw NSError(domain: "CaptureExtendedInteractionTests", code: 10) }
        // The TextEditor owns an inner scroll view. Reachability must use the
        // enclosing panel's scroll, not move text within that editor.
        var panelScrolls: [NSScrollView] = [], ancestor = editor.superview
        while let current = ancestor {
            if let scroll = current as? NSScrollView, scroll !== editor.enclosingScrollView { panelScrolls.append(scroll) }
            ancestor = current.superview
        }
        try expect(panelScrolls.count == 1, "Narrow Extended composer belongs to one outer panel ScrollView")
        let panel = panelScrolls[0]
        guard let document = panel.documentView else { throw NSError(domain: "CaptureExtendedInteractionTests", code: 11) }
        func reveal(_ id: String) async throws -> ExtendedAXNode {
            for _ in 0..<4 {
                let target = try await find(host, id: id)
                let rect = document.convert(window.convertFromScreen(target.frame), from: nil)
                _ = document.scrollToVisible(rect.insetBy(dx: 0, dy: -4))
                panel.reflectScrolledClipView(panel.contentView)
                await settle(host)
                let current = try await find(host, id: id)
                let panelViewport = window.convertToScreen(panel.contentView.convert(panel.contentView.bounds, to: nil))
                let hostViewport = window.convertToScreen(host.convert(host.bounds, to: nil))
                let usable = panelViewport.intersection(hostViewport)
                if current.frame.width > 0 && current.frame.height > 0 && usable.contains(current.frame) { return current }
            }
            let target = try await find(host, id: id)
            let viewport = window.convertToScreen(panel.contentView.convert(panel.contentView.bounds, to: nil))
            fputs("EXTENDED_SCROLL_FAILURE id=\(id) target=\(NSStringFromRect(target.frame)) viewport=\(NSStringFromRect(viewport)) clip=\(NSStringFromRect(panel.contentView.bounds)) document=\(NSStringFromRect(document.frame))\n", stderr)
            throw NSError(domain: "CaptureExtendedInteractionTests", code: 12,
                userInfo: [NSLocalizedDescriptionKey: "Narrow Extended control must fit inside its usable scroll viewport: \(id)"])
        }
        do {
            _ = try await reveal("capture-comment-composer")
            try expect(window.makeFirstResponder(editor), "Narrow Extended composer accepts native editing focus")
            let reply = "A reachable narrow Extended reply · שלום · 日本語"
            editor.insertText(reply, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            await settle(host)
            try expect(draft.commentComposer == reply, "Narrow Extended native input binds the complete reply")
            _ = window.makeFirstResponder(nil)
            let post = try await reveal("capture-post-comment")
            try render(host, name: "extended-narrow-post-visible")
            try click(post, in: window); await settle(host)
            try expect(capture.commentThread.count == thread.count + 1
                && Array(capture.commentThread.dropLast()) == thread && capture.commentThread.last?.text == reply
                && draft.commentComposer.isEmpty,
                "A visible narrow Extended Post click appends exactly one reply and clears its draft")
            let saved = try CaptureRepository(root: root).load().first { $0.id == capture.id }
            try expect(saved?.commentEntries == capture.commentThread && saved?.comment == capture.comment,
                "The narrow Extended pointer-posted reply is committed to the metadata repository")
            let after = try metadataWithoutComments(CaptureSnapshot(capture))
            try expect(before == after, "Narrow Extended posting leaves every non-comment field unchanged")
            try render(host, name: "extended-narrow-posted")
        } catch {
            try? render(host, name: "extended-narrow-post-failure")
            throw error
        }
    }

    private static func imageInput(in view: NSView) -> CaptureZoomInteractionView? {
        if let input = view as? CaptureZoomInteractionView { return input }
        return view.subviews.lazy.compactMap { imageInput(in: $0) }.first
    }

    private static func checkExtendedTaskComments(state: AppState, controller: CaptureExtendedWindowController,
                                                  theme: ThemeSettings, root: URL) async throws {
        let originalTextSize = theme.textSize
        let originalSize = controller.window.contentLayoutRect.size
        defer {
            controller.window.performClose(nil)
            theme.setTextSize(originalTextSize)
            controller.window.setContentSize(originalSize)
        }
        theme.setTextSize(.extraLarge)
        let task = try state.store.createTask(text: "Fictional task with one Extended conversation")
        let first = try state.store.appendComment(task, text: "Keep the first saved decision visible.")
        state.openCapture(task.id)
        let draft = state.selectedDraft!
        state.openExtendedCapture(task.id)
        guard let host = controller.window.contentView else { throw NSError(domain: "ExtendedQA", code: 12) }
        for width: CGFloat in [480, 1020] {
            controller.window.setContentSize(CGSize(width: width, height: 760))
            await settle(host)
            let composer = try await find(host, id: "capture-comment-composer")
            let saved = try await find(host, id: "capture-comment-card-" + first.id.uuidString)
            let inputs = nodes(host).filter { $0.identifier == "capture-comment-composer" && !$0.frame.isEmpty }
            // The hidden placeholder and editor navigation region inherit this
            // identifier too. Count editable native fields, not decorative AX nodes.
            let nativeInputs = inputs.compactMap { $0.object as? NSTextView }
                .filter { $0.isEditable && !$0.isHiddenOrHasHiddenAncestor }
            let distinctInputFrames = Set(nativeInputs.map {
                NSStringFromRect(controller.window.convertToScreen($0.convert($0.bounds, to: nil)))
            })
            print("EXTENDED_TASK_COMMENT_GEOMETRY width=\(Int(width)) isTask=\(task.isTask) recovered=\(draft.comment != task.comment) editing=\(draft.editingCommentID?.uuidString ?? "none") host=\(NSStringFromRect(host.bounds)) window=\(NSStringFromRect(controller.window.frame)) distinctInputFrames=\(distinctInputFrames.count) composerLabel=\(String(reflecting: composer.label)) composerFrame=\(NSStringFromRect(composer.frame)) savedFrame=\(NSStringFromRect(saved.frame)) historyBeforeInput=\(saved.frame.minY >= composer.frame.maxY - 1)")
            for input in inputs {
                print("EXTENDED_TASK_COMMENT_INPUT role=\(input.role) label=\(String(reflecting: input.label)) frame=\(NSStringFromRect(input.frame)) nativeType=\(String(describing: type(of: input.object)))")
            }
            for editor in nodes(host).compactMap({ $0.object as? NSTextView }).filter({ $0.isEditable }) {
                let frame = controller.window.convertToScreen(editor.convert(editor.bounds, to: nil))
                let native = ExtendedAXNode(object: editor)
                print("EXTENDED_TASK_EDITABLE_TEXT nativeType=\(String(describing: type(of: editor))) id=\(native.identifier ?? "") label=\(String(reflecting: native.label)) frame=\(NSStringFromRect(frame)) hidden=\(editor.isHidden) hiddenAncestor=\(editor.isHiddenOrHasHiddenAncestor) fieldEditor=\(editor.isFieldEditor) firstResponder=\(controller.window.firstResponder === editor)")
            }
            try render(host, name: "extended-task-comments-\(Int(width))-font140-before-assertions")
            try expect(Set(nativeInputs.map { ObjectIdentifier($0) }).count == 1
                && distinctInputFrames.count == 1 && composer.object === nativeInputs.first,
                "Extended task Comments exposes one distinct input target at \(Int(width)) points")
            try expect(composer.label == "Write a comment",
                "Extended task Comments labels its ready input at \(Int(width)) points")
            try expect(saved.frame.minY >= composer.frame.maxY - 1,
                "Extended task Comments places its saved conversation before the input at \(Int(width)) points")
            try expect(!nodes(host).contains {
                ["detail-section-comments", "capture-close-comment-composer"].contains($0.identifier ?? "")
                    || ["New comment", "Comments"].contains($0.label)
            }, "Extended task Comments has no second section heading or disclosure beside its selected tab")
            let reminder = try await find(host, id: "capture-tab-reminder")
            try expect(reminder.press(), "Extended task keeps the native Reminder tab")
            await settle(host)
            _ = try await find(host, id: "capture-reminder-panel")
            let comments = try await find(host, id: "capture-tab-comments")
            try expect(comments.press(), "Extended task returns to the same comment conversation")
            await settle(host)
            _ = try await find(host, id: "capture-comment-composer")
            if width == 480 {
                try await narrowCommentPosting(host, window: controller.window, capture: task, draft: draft, root: root)
                _ = try await find(host, id: "capture-comment-composer")
                try expect(draft.commentComposer.isEmpty && task.commentCount == 2,
                    "Posting in the narrow Extended task keeps the empty input ready beside two saved comments")
                let edit = try await find(host, id: "edit-comment-" + first.id.uuidString)
                try expect(edit.press(), "Extended task can edit the existing saved comment")
                await settle(host)
                try expect(draft.editingCommentID == first.id && draft.commentComposer == first.text,
                    "Extended task edit reuses the same recoverable draft")
                let cancel = try await find(host, id: "capture-cancel-comment-edit")
                try expect(cancel.press(), "Extended task can cancel the comment edit")
                await settle(host)
                try expect(draft.editingCommentID == nil && draft.commentComposer.isEmpty
                    && task.commentThread.first == first && task.commentCount == 2,
                    "Cancel preserves the saved Extended conversation and leaves one ready input")
            }
            try render(host, name: "extended-task-comments-\(Int(width))-font140")
        }
    }

    private static func checkExtendedTaskReading(state: AppState, controller: CaptureExtendedWindowController) async throws {
        let store = state.store
        let task = try store.createTask(text: "Original fictional extended task", planning: TaskPlanning(checklist: [
            TaskChecklistItem(text: "First visible step"), TaskChecklistItem(text: "Finished step", isCompleted: true)]))
        state.openCapture(task.id)
        let draft = state.selectedDraft!
        draft.title = "Unsaved extended task title"
        draft.comment = "Current task description"
        draft.pendingChecklistText = "Pending next step"
        state.openExtendedCapture(task.id)
        guard let host = controller.window.contentView else { throw NSError(domain: "ExtendedQA", code: 4) }
        await settle(host)
        let node = try await find(host, id: "capture-preview-text-body")
        guard let reader = node.object as? NSTextView else { throw NSError(domain: "ExtendedQA", code: 5) }
        try expect(reader.string == DetailTaskReadingContent.text(capture: task, draft: draft)
            && reader.string.contains(draft.title) && reader.string.contains(draft.comment)
            && reader.string.contains("☐ First visible step") && reader.string.contains("☑ Finished step")
            && reader.string.contains(draft.pendingChecklistText),
            "The actual Extended task reader shows its live title, description and complete checklist")
        let nativeIdentity = ObjectIdentifier(reader)
        draft.title = "Revised live extended task title"
        draft.pendingChecklistText = "Revised pending next step"
        await settle(host)
        let updatedNode = try await find(host, id: "capture-preview-text-body")
        try expect((updatedNode.object as? NSTextView).map(ObjectIdentifier.init) == nativeIdentity
            && reader.string == DetailTaskReadingContent.text(capture: task, draft: draft),
            "Live draft edits update the large task reader without replacing its native view")
        try expect(controller.captureID == task.id && state.selectedDraft === draft
            && nodes(host).contains { $0.identifier == "extended-capture-side-panel" }
            && task.title == "Original fictional extended task" && task.comment.isEmpty,
            "The Extended reader retains the parent task sidebar/draft and never commits its pending edits")
        controller.window.performClose(nil)

        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        bitmap.bitmapData?.initialize(repeating: 255, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
        let png = bitmap.representation(using: .png, properties: [:])!
        let pdf = PDFDocument()
        pdf.insert(PDFPage(image: NSImage(data: png)!)!, at: 0)
        for (filename, bytes) in [("Fictional primary image.png", png),
                                  ("Fictional primary document.pdf", pdf.dataRepresentation()!)] {
            let parent = try store.createTask(text: "Parent for " + filename)
            let attachment = try await store.importData(bytes, filename: filename, parentTask: parent)
            state.openCapture(parent.id)
            let parentDraft = state.selectedDraft!
            parentDraft.pendingChecklistText = "Parent task remains editable"
            state.openExtendedCapture(parent.id)
            guard let mediaHost = controller.window.contentView else { throw NSError(domain: "ExtendedQA", code: 6) }
            for _ in 0..<30 {
                await settle(mediaHost)
                let ready = attachment.kind == .image ? imageInput(in: mediaHost) != nil : pdfView(in: mediaHost)?.document != nil
                if ready { break }
            }
            if attachment.kind == .image {
                try expect(imageInput(in: mediaHost)?.zoom === controller.zoom
                    && controller.zoom.contentSize == CGSize(width: 8, height: 8),
                    "An image attached to a plain task becomes its loaded, independently zoomable Extended preview")
            } else {
                try expect(pdfView(in: mediaHost)?.document?.pageCount == 1
                    && pdfView(in: mediaHost)?.document?.documentURL?.standardizedFileURL
                        == store.managedURL(for: attachment)?.standardizedFileURL,
                    "A PDF attached to a plain task opens the exact managed attachment in native PDFKit")
            }
            try expect(controller.captureID == parent.id && state.selectedCapture === parent
                && state.selectedDraft === parentDraft && parentDraft.pendingChecklistText == "Parent task remains editable"
                && nodes(mediaHost).contains { $0.identifier == "extended-capture-side-panel" }
                && attachment.parentTaskID == parent.id,
                "Showing a task's attachment keeps the parent identity, pending edits, sidebar and file relationship")
            controller.window.performClose(nil)
        }

        let changingTask = try store.createTask(text: "Fictional changing primary attachment")
        state.openCapture(changingTask.id)
        state.openExtendedCapture(changingTask.id)
        guard let changingHost = controller.window.contentView else { throw NSError(domain: "ExtendedQA", code: 11) }
        await settle(changingHost)
        try expect(!controller.zoom.isEnabled, "A plain task starts as a fixed-scale reader")
        let image = try await store.importData(png, filename: "Changing attachment.png", parentTask: changingTask)
        for _ in 0..<30 {
            await settle(changingHost)
            if imageInput(in: changingHost)?.zoom === controller.zoom { break }
        }
        try expect(controller.zoom.isEnabled && imageInput(in: changingHost)?.zoom === controller.zoom,
            "Attaching an image enables the mounted task's image preview without reopening the task")
        try store.moveToTrash(image)
        await settle(changingHost)
        try expect(!controller.zoom.isEnabled && imageInput(in: changingHost) == nil
            && nodes(changingHost).contains { $0.identifier == "capture-preview-text-body" },
            "Removing the image restores the mounted task's fixed text reader and clears image controls")
        controller.window.performClose(nil)
    }

    private static func run() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinExtendedQA-\(UUID())")
        let suite = "DaBinExtendedQA.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let store = try CaptureStore(root: root)
        let coordinator = ApplicationCoordinator(store: store, defaults: defaults,
            notificationClient: ExtendedReminderClient(), taskTimerPrimaryScreen: { nil })
        let state = coordinator.state
        defer {
            coordinator.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let note = try store.createNote(text: "Client feedback\n\nPlease keep the complete original and review the final artwork.\n\n" + String(repeating: "A longer capture stays readable and can be reused. שלום · 日本語\n", count: 18))
        try store.save(captures: [note])
        _ = try store.appendComment(note, text: "First review is ready.")
        state.openCapture(note.id)
        let draft = state.selectedDraft!
        let detail = NSHostingView(rootView: DetailScreen(state: state, capture: note, draft: draft))
        let page = NSWindow(contentRect: CGRect(x: -10_000, y: -10_000, width: 660, height: 820),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        page.isReleasedWhenClosed = false
        page.contentView = detail
        page.orderFront(nil)
        defer { page.orderOut(nil); page.contentView = nil; page.close() }
        await settle(detail)
        _ = await Task.detached {
            let process = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(process, kAXWindowsAttribute as CFString, &windows)
        }.value
        await settle(detail)
        try expect(!nodes(detail).contains { $0.label == "Pin" || $0.label == "Unpin" || $0.help == "Pin capture" },
                   "Capture page has no dead pin target or tooltip")
        _ = try await find(detail, id: "capture-extended-canvas")
        try expect(!nodes(detail).contains { $0.identifier == "detail-preview-open-extended" },
                   "Ordinary detail opens its full interactive preview without an expansion gate")
        // The separate legacy utility window remains an explicit secondary
        // command, while the ordinary capture page is already readable.
        state.openExtendedCapture(note.id)
        await settle(detail)
        let extended = coordinator.extendedView
        try expect(extended.window.isVisible && extended.captureID == note.id,
                   "Production callback presents a separate Extended View for the selected capture")
        try expect(state.route == .detail && state.selectedCapture?.id == note.id && state.selectedDraft === draft,
                   "Opening Extended View preserves mounted detail and its draft")
        guard let host = extended.window.contentView else { throw NSError(domain: "ExtendedQA", code: 1) }
        await settle(host)
        extended.window.setContentSize(CGSize(width: 1020, height: 760))
        await settle(host)
        let scale = extended.zoom.scale
        try expect(!extended.zoom.isEnabled && !nodes(host).contains { $0.identifier == "capture-zoom-in" },
                   "A text capture's standalone reader has no zoom controls")
        extended.zoom.zoomIn()
        try expect(extended.zoom.scale == scale, "A zoom request leaves the text reader at its original scale")
        let commentTab = try await find(host, id: "capture-tab-comments")
        let reminderTab = try await find(host, id: "capture-tab-reminder")
        try expect(commentTab.frame.height >= 44 && reminderTab.frame.height >= 44,
                   "Both section tabs have prominent click targets")
        try expect(commentTab.label.contains("1"), "Comments tab announces saved comment count")
        try expect(reminderTab.press(), "Reminder tab is accessible")
        await settle(host)
        try expect(extended.zoom.scale == scale && nodes(host).contains { $0.identifier == "capture-reminder-panel" },
                   "Reminder selection preserves zoom while revealing scheduling controls")
        try render(host, name: "extended-wide-reminder")
        try expect(commentTab.press(), "Comments tab is accessible")
        await settle(host)
        try expect(extended.zoom.scale == scale, "Returning to Comments preserves zoom")
        try expect(!note.isTask && draft.editingCommentID == nil && draft.comment == note.comment,
                   "The legacy Extended comment fixture remains a non-task without an edit or recovery state")
        let commentNodes = nodes(host)
        let hasNewCommentHeading = commentNodes.contains { $0.label == "New comment" }
        if !hasNewCommentHeading {
            for item in commentNodes where ["AXStaticText", "AXTextArea", "AXTextField"].contains(item.role)
                || item.identifier?.contains("comment") == true {
                print("EXTENDED_COMMENT_HEADER_AX role=\(item.role) id=\(item.identifier ?? "") text=\(String(reflecting: item.label)) frame=\(NSStringFromRect(item.frame))")
            }
        }
        try expect(hasNewCommentHeading, "A non-task capture retains its existing labeled comment composer")
        draft.commentComposer = "Second reply from Extended View."
        await settle(host)
        try render(host, name: "extended-wide-comments")
        let post = try await find(host, id: "capture-post-comment")
        try expect(post.press(), "Post comment uses real native action")
        await settle(host)
        try expect(note.commentCount == 2 && draft.commentComposer.isEmpty,
                   "Posting appends to the thread without losing the first reply")
        draft.editingCommentID = note.commentThread[1].id
        draft.commentComposer = "Edited second reply."
        try expect(state.postDetailComment(note, draft: draft) && note.commentCount == 2,
                   "Editing preserves reply count and identity")
        let due = Date().addingTimeInterval(3600)
        try expect(state.setDetailReminder(note, date: due) && note.reminderAt == due,
                   "Scheduling saves the selected capture reminder independently of comments")
        await settle(host)
        _ = try await find(host, id: "capture-tab-reminder").press()
        await settle(host)
        let remove = try await find(host, id: "capture-remove-reminder")
        try expect(remove.press(), "Remove reminder is a native accessible action")
        await settle(host)
        try expect(note.reminderAt == nil && note.commentCount == 2, "Removing the reminder preserves the comment thread")
        extended.window.setContentSize(CGSize(width: 480, height: 570))
        await settle(host)
        try expect(host.bounds.width >= 480 && nodes(host).contains { $0.identifier == "capture-tab-reminder" },
                   "Narrow Extended View keeps the accessible bottom panel")
        try render(host, name: "extended-narrow-reminder")
        _ = try await find(host, id: "capture-tab-comments").press()
        await settle(host)
        try render(host, name: "extended-narrow-comments")
        try await narrowCommentPosting(host, window: extended.window, capture: note, draft: draft, root: root)
        try expect(extended.zoom.scale == scale, "Responsive reflow preserves the text reader scale")
        let rememberedFrame = extended.window.frame
        extended.window.cancelOperation(nil)
        await settle(detail)
        try expect(!extended.window.isVisible && state.route == .detail && state.selectedDraft === draft,
                   "Escape closes Extended View and retains the originating capture page")
        state.openExtendedCapture(note.id)
        await settle(extended.window.contentView!)
        try expect(extended.zoom.scale == scale && extended.window.frame.size == rememberedFrame.size,
                   "Reopening the same capture retains its zoom and chosen window size")
        state.workspaceZoom.isZoomEnabled = false
        try expect(!extended.zoom.isEnabled && !extended.zoom.canZoomIn,
            "The standalone Extended View follows the same persisted master zoom setting")
        if let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: extended.window.windowNumber,
            context: nil, characters: "+", charactersIgnoringModifiers: "+", isARepeat: false, keyCode: 24) {
            try expect(extended.window.performKeyEquivalent(with: key) && extended.zoom.scale == scale,
                "The disabled standalone window consumes native zoom shortcuts before document responders")
        } else { throw NSError(domain: "ExtendedQA", code: 10) }
        state.workspaceZoom.isZoomEnabled = true
        try expect(!extended.zoom.isEnabled, "Reenabling global zoom keeps a text capture at fixed scale")
        extended.window.performClose(nil)
        try render(detail, name: "capture-detail")
        let other = try store.createNote(text: "A second reminder")
        extended.showCompletedReminders([
            TaskTimerCompletion(taskID: note.id, title: note.title),
            TaskTimerCompletion(taskID: other.id, title: other.title)])
        await settle(extended.window.contentView!)
        try expect(extended.window.isVisible && extended.captureID == nil,
                   "Multiple acknowledged reminders open one list instead of losing a receipt")
        extended.window.performClose(nil)
        try expect(store.captures.count == 2, "Extended View never deletes captures")
        try await checkExtendedTaskReading(state: state, controller: extended)
        try await checkExtendedTaskComments(state: state, controller: extended, theme: coordinator.theme, root: root)
        print("Capture Extended View QA passed (\(checks) checks)")
    }
}
