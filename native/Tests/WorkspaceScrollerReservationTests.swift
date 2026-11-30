import AppKit
import Foundation

@main @MainActor struct WorkspaceScrollerReservationTests {
    private static var checks = 0

    private static func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        if !value() { throw NSError(domain: "WorkspaceScrollerReservationTests", code: checks,
                                   userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    static func main() async {
        do { try await run(); print("PASS: \(checks) native scroller reservation, width, style and release checks") }
        catch { fputs("FAIL: \(error)\n", stderr); exit(1) }
    }

    private static func settle(_ scroll: NSScrollView) async {
        scroll.tile()
        scroll.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(20))
        scroll.layoutSubtreeIfNeeded()
    }

    private static func run() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let panel = NSPanel(contentRect: NSRect(x: -10_000, y: -10_000, width: 400, height: 300),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = false
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let document = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 100))
        scroll.documentView = document
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        panel.contentView = scroll
        panel.orderBack(nil)
        let reservation = WorkspaceScrollerReservation()
        defer { reservation.restore(); panel.orderOut(nil); panel.contentView = nil; panel.close() }
        scroll.scrollerStyle = .legacy
        await settle(scroll)
        try expect(!panel.isKeyWindow && !panel.isMainWindow && panel.frame.maxX < 0,
                   "The native scrollbar fixture remains offscreen and non-key")
        reservation.update(scrollView: scroll, reservesLegacyScroller: true)
        await settle(scroll)
        try expect(scroll.scrollerStyle == .legacy && !scroll.autohidesScrollers,
                   "An opted-in Classic column reserves a legacy scrollbar without changing its style")
        let shortWidth = scroll.contentView.frame.width
        try expect(shortWidth < scroll.bounds.width - 5, "A short document has a real reserved native gutter")
        document.setFrameSize(NSSize(width: 380, height: 1_000))
        await settle(scroll)
        try expect(abs(scroll.contentView.frame.width - shortWidth) < 0.5,
                   "Growing media across the viewport height preserves the content width")
        document.setFrameSize(NSSize(width: 380, height: 100))
        await settle(scroll)
        try expect(abs(scroll.contentView.frame.width - shortWidth) < 0.5,
                   "Shrinking media below the viewport height preserves the content width")
        scroll.scrollerStyle = .overlay
        try expect(scroll.autohidesScrollers, "Native overlay style immediately restores automatic hiding")
        scroll.scrollerStyle = .legacy
        try expect(!scroll.autohidesScrollers, "Native legacy style immediately re-reserves its gutter")
        reservation.update(scrollView: scroll, reservesLegacyScroller: false)
        try expect(scroll.autohidesScrollers && scroll.scrollerStyle == .legacy,
                   "Leaving Classic restores the prior autohide policy without changing native style")
        scroll.scrollerStyle = .overlay
        scroll.scrollerStyle = .legacy
        try expect(scroll.autohidesScrollers, "A released column no longer observes or overrides style changes")
        reservation.update(scrollView: scroll, reservesLegacyScroller: true)
        scroll.autohidesScrollers = true
        reservation.update(scrollView: scroll, reservesLegacyScroller: true)
        try expect(!scroll.autohidesScrollers, "A normal native-property update reasserts the active reservation")
        let replacement = NSScrollView(frame: scroll.frame)
        replacement.scrollerStyle = .legacy
        replacement.autohidesScrollers = true
        reservation.update(scrollView: replacement, reservesLegacyScroller: true)
        try expect(scroll.autohidesScrollers && !replacement.autohidesScrollers,
                   "Changing native scroll identity releases the old column and reserves only the new one")
        reservation.restore()
        try expect(replacement.autohidesScrollers, "Teardown restores the replacement column's original policy")
        replacement.autohidesScrollers = false
        reservation.update(scrollView: replacement, reservesLegacyScroller: true)
        reservation.restore()
        try expect(!replacement.autohidesScrollers, "Teardown preserves a pre-existing always-visible native policy")
        replacement.autohidesScrollers = true
        reservation.update(scrollView: replacement, reservesLegacyScroller: true)
        reservation.update(scrollView: nil, reservesLegacyScroller: true)
        try expect(replacement.autohidesScrollers, "Loss of the native viewport releases the last reservation")
        reservation.restore()
        try expect(replacement.autohidesScrollers, "Repeated teardown is a no-op")
        try await checkTakeover()
    }

    private static func checkTakeover() async throws {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        scroll.scrollerStyle = .legacy
        scroll.autohidesScrollers = true
        let first = WorkspaceScrollerReservation()
        let second = WorkspaceScrollerReservation()
        first.update(scrollView: scroll, reservesLegacyScroller: true)
        second.update(scrollView: scroll, reservesLegacyScroller: true)
        try expect(!scroll.autohidesScrollers, "A replacement owner preserves the same-scroll legacy reservation")
        first.restore()
        try expect(!scroll.autohidesScrollers, "Retired-owner teardown cannot undo a replacement's gutter")
        scroll.scrollerStyle = .overlay
        try expect(scroll.autohidesScrollers, "The replacement inherits the original true baseline instead of the forced false value")
        first.restore()
        try expect(scroll.autohidesScrollers, "Retired-owner teardown cannot change the replacement's overlay policy")
        scroll.scrollerStyle = .legacy
        try expect(!scroll.autohidesScrollers, "Only the replacement observes native legacy transitions after takeover")
        let replacement = NSScrollView(frame: scroll.frame)
        replacement.scrollerStyle = .legacy
        replacement.autohidesScrollers = true
        first.update(scrollView: replacement, reservesLegacyScroller: true)
        replacement.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.scrollerStyle = .legacy
        try expect(replacement.autohidesScrollers,
                   "Retired KVO from the former view cannot reassert a reused policy's different viewport")
        second.restore()
        try expect(scroll.autohidesScrollers, "The final same-scroll owner restores the pre-first-owner baseline")
        scroll.scrollerStyle = .overlay
        scroll.scrollerStyle = .legacy
        try expect(scroll.autohidesScrollers, "Neither retired observation remains after final restoration")
        first.update(scrollView: replacement, reservesLegacyScroller: true)
        first.restore()
        try expect(replacement.autohidesScrollers, "A retired policy can safely own and release a different native view")

        scroll.autohidesScrollers = false
        first.update(scrollView: scroll, reservesLegacyScroller: true)
        second.update(scrollView: scroll, reservesLegacyScroller: true)
        first.restore()
        second.restore()
        try expect(!scroll.autohidesScrollers, "A same-scroll takeover preserves an original false native baseline")
        scroll.autohidesScrollers = true
        weak var releasedOwner: WorkspaceScrollerReservation?
        autoreleasepool {
            let owner = WorkspaceScrollerReservation()
            releasedOwner = owner
            owner.update(scrollView: scroll, reservesLegacyScroller: true)
        }
        try expect(releasedOwner == nil, "The ownership registry and KVO closure do not retain a disappeared policy")
        second.update(scrollView: scroll, reservesLegacyScroller: true)
        second.restore()
        try expect(scroll.autohidesScrollers, "A replacement recovers the original baseline from an owner that disappeared without explicit teardown")

        weak var releasedScroll: NSScrollView?
        autoreleasepool {
            let transient = NSScrollView(frame: .zero)
            transient.scrollerStyle = .legacy
            transient.autohidesScrollers = true
            let old = WorkspaceScrollerReservation()
            let current = WorkspaceScrollerReservation()
            old.update(scrollView: transient, reservesLegacyScroller: true)
            current.update(scrollView: transient, reservesLegacyScroller: true)
            old.restore()
            current.restore()
            releasedScroll = transient
        }
        await settle(scroll)
        try expect(releasedScroll == nil, "Weak-key ownership releases a restored native scroll view after same-view takeover")
        weak var orphanScroll: NSScrollView?
        autoreleasepool {
            let transient = NSScrollView(frame: .zero)
            transient.scrollerStyle = .legacy
            let owner = WorkspaceScrollerReservation()
            owner.update(scrollView: transient, reservesLegacyScroller: true)
            orphanScroll = transient
        }
        await settle(scroll)
        try expect(orphanScroll == nil, "Weak-key ownership has no view retention cycle even when its owner disappears")
    }

}
