import AppKit
import ApplicationServices
import SwiftUI

@MainActor private final class CalendarReminderClient: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .denied }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws {}
    func removePending(_ identifiers: [String]) {}
    func removeDelivered(_ identifiers: [String]) {}
}

@MainActor private struct CalendarAXNode {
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
        [value("accessibilityLabel"), value("accessibilityTitle"), attribute("AXTitle"), attribute("AXDescription")]
            .compactMap { $0 as? String }.first { !$0.isEmpty } ?? ""
    }
    var textValue: String { (value("accessibilityValue") as? String) ?? (attribute("AXValue") as? String) ?? "" }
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

@main @MainActor private final class TimelineCalendarTests: NSObject, NSApplicationDelegate {
    private static var checks = 0
    private var result = 1
    static func main() {
        let application = NSApplication.shared
        let delegate = TimelineCalendarTests()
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
            catch { result = 1; fputs("FAIL: \(error)\n", stderr) }
            if result == 0 { print("COMPLETE: TimelineCalendarTests finished every fixture and cleanup") }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                subtype: 0, data1: 0, data2: 0)!, atStart: true)
        }
    }
    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        if !condition() { throw NSError(domain: "TimelineCalendarTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    private static func settle() async { try? await Task.sleep(for: .milliseconds(180)) }
    private static func nodes(_ view: NSView) -> [CalendarAXNode] {
        view.layoutSubtreeIfNeeded()
        var found: [CalendarAXNode] = []
        var seen = Set<ObjectIdentifier>()
        func visit(_ value: Any, _ depth: Int) {
            guard depth < 50, let object = value as? NSObject, seen.insert(ObjectIdentifier(object)).inserted else { return }
            let node = CalendarAXNode(object: object)
            found.append(node)
            node.children.forEach { visit($0, depth + 1) }
        }
        visit(view, 0)
        NSAccessibility.unignoredChildren(from: [view]).forEach { visit($0, 0) }
        return found
    }
    private static func find(_ view: NSView, _ id: String) async throws -> CalendarAXNode {
        for _ in 0..<12 {
            if let node = nodes(view).first(where: { $0.identifier == id }) { return node }
            await settle()
        }
        throw NSError(domain: "TimelineCalendarTests", code: 2,
                      userInfo: [NSLocalizedDescriptionKey: "Missing \(id): \(nodes(view).map { $0.identifier ?? $0.label })"])
    }
    private static func press(_ view: NSView, _ id: String) async throws {
        let node = try await find(view, id)
        try expect(node.press(), "Accessible action for \(id)")
        await settle()
    }
    private static func postCalendarKey(_ code: UInt16, _ text: String, modifiers: NSEvent.ModifierFlags = [],
                                        owning window: NSWindow) async throws {
        guard let key = NSApp.keyWindow, key === window || key.parent === window else {
            throw NSError(domain: "TimelineCalendarTests", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "The calendar fixture must own the key window"])
        }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: key.windowNumber,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
            NSApp.postEvent(event, atStart: false)
        }
        await settle()
    }
    private static func render(_ view: NSView, _ name: String) throws {
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("build/qa/week-calendar")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw CocoaError(.fileWriteUnknown) }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: directory.appendingPathComponent(name + ".png"))
    }
    private static func checkMidnightTransitions() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Asuncion")!
        let october = calendar.date(from: DateComponents(year: 2023, month: 10, day: 1, hour: 12))!
        let cells = TimelineCalendarLayout.cells(in: october, calendar: calendar).compactMap { $0 }
        try expect(cells.map { calendar.component(.day, from: $0) } == Array(1...31),
                   "A month that starts with a skipped midnight still contains every civil date")
        try expect(cells.allSatisfy { $0 == calendar.startOfDay(for: $0) },
                   "Each picker cell matches the selection even after a month starts at 01:00")
        let week = WeeklyDateSelection.trailingWeek(ending: october, calendar: calendar, now: october)
        try expect(week.count == 7 && Set(week).count == 7 && week.allSatisfy { $0 == calendar.startOfDay(for: $0) },
                   "Last 7 days uses the same day keys when midnight is skipped")

        calendar.timeZone = TimeZone(identifier: "America/Havana")!
        let november = calendar.date(from: DateComponents(year: 2020, month: 11, day: 5, hour: 12))!
        let repeatedMidnightWeek = WeeklyDateSelection.trailingWeek(ending: november, calendar: calendar, now: november)
        try expect(repeatedMidnightWeek.allSatisfy { $0 == calendar.startOfDay(for: $0) },
                   "A repeated midnight has one identity in both picker and board")
    }

    private static func checkAIWorkFilters(state: AppState, defaults: UserDefaults, window: NSWindow) async throws {
        let date = Calendar.current.startOfDay(for: Date())
        guard let plain = try state.store.capture(text: "Claude mentioned figma here", at: date).first else {
            throw CocoaError(.fileReadCorruptFile)
        }
        func save(_ source: String, _ thread: String, server: String?, filename: String? = nil) async throws -> UUID {
            var receipt = AIWorkReceipt(schemaVersion: 1, source: source, workspace: "/" + source,
                threadID: thread.replacingOccurrences(of: " ", with: "-"), threadTitle: thread, parentThreadID: nil, turnID: "a",
                occurredAt: date, prompt: thread, outputs: filename.map {
                    [.init(id: "board", path: $0, operation: "referenced", content: nil)]
                } ?? [])
            receipt.mcpServers = server.map { [$0] }
            let saved = try await state.store.importAIWork(receipt, projectName: nil)
            guard let id = saved.first?.id else { throw CocoaError(.fileReadCorruptFile) }
            return id
        }
        let combined = try await save("Claude", "Board with drawings", server: "figma")
        let claudeOnly = try await save("Claude", "Review plan", server: nil)
        let serverOnly = try await save("Codex", "Build board", server: "figma", filename: "Exports/board.png")
        let historyOnly = try await save("Codex", "Discuss board", server: "figma")
        defaults.set("bubble", forKey: ThemeSettings.workspaceStyleKey)
        let theme = ThemeSettings(defaults: defaults, systemDarkMode: false, offersBubbleStyle: true)
        state.selectedDay = date
        state.setWeekEndingDay(date)
        state.isBoardVisible = true
        for (route, width) in [(BoardRoute.daily, CGFloat(380)), (.weekly, 1060)] {
            state.route = route
            let host = NSHostingView(rootView: BoardView(state: state, theme: theme)
                .environment(\.daBinWorkspaceStyle, .bubble))
            host.sizingOptions = []
            host.autoresizingMask = [.width, .height]
            window.setContentSize(NSSize(width: width, height: 640))
            window.contentView = host
            window.makeKeyAndOrderFront(nil)
            await settle()
            try expect(abs(host.bounds.width - width) < 1, "Calendar uses the requested \(width)-point width")
            func shown() -> Set<UUID> {
                Set((route == .daily ? state.dailyCaptureSnapshot.captures : state.weeklyCaptureSnapshot.visibleCaptures).map(\.id))
            }
            func choose(_ title: String, in id: String) async throws {
                let trigger = try await find(host, id)
                if trigger.role != "AXPopUpButton" {
                    try await press(host, id)
                    try expect(nodes(host).contains {
                        $0.identifier?.contains("-choice-") == true && $0.label == title && $0.press()
                    }, "Choose \(title) in the calendar")
                    await settle()
                    return
                }

                // Native picker rows live in an AppKit tracking loop outside the view hierarchy.
                @MainActor final class Tracking { var menu: NSMenu? }
                let tracking = Tracking()
                let center = NotificationCenter.default
                let token = center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
                    MainActor.assumeIsolated { tracking.menu = note.object as? NSMenu }
                }
                let timer = Timer(timeInterval: 0.04, repeats: true) { _ in
                    MainActor.assumeIsolated { tracking.menu?.cancelTrackingWithoutAnimation() }
                }
                RunLoop.main.add(timer, forMode: .common)
                RunLoop.main.add(timer, forMode: .eventTracking)
                defer { timer.invalidate(); center.removeObserver(token) }
                try expect(trigger.press(), "Open the calendar picker for \(title)")
                for _ in 0..<10 where tracking.menu == nil { await settle() }
                guard let menu = tracking.menu, let item = menu.item(withTitle: title) else {
                    throw NSError(domain: "TimelineCalendarTests", code: 5,
                        userInfo: [NSLocalizedDescriptionKey: "Missing menu choice \(title) in \(tracking.menu?.items.map(\.title) ?? [])"])
                }
                try expect(item.isEnabled && !item.isHidden && item.action != nil, "\(title) is an actionable menu row")
                menu.performActionForItem(at: menu.index(of: item))
                await settle()
            }
            let start = shown()
            try expect(start.isSuperset(of: [combined, claudeOnly, serverOnly, plain.id]) && !start.contains(historyOnly),
                       "The calendar includes deliverables, saved provider exchanges and notes while hiding plain Codex turns")
            try await press(host, "timeline-ai-filters")
            try await press(host, "timeline-ai-work-only")
            try expect(shown() == [combined, claudeOnly, serverOnly],
                       "One AI work filter shows all imported providers while excluding ordinary captures")
            try await press(host, "timeline-ai-work-only")
            try expect(shown() == start, "Disabling the AI work filter restores the same calendar cards")
            try await choose("Claude", in: "timeline-ai-tool-picker")
            try expect(shown() == [combined, claudeOnly], "Tool excludes Codex and an ordinary note mentioning Claude")
            try await choose("figma", in: "timeline-mcp-server-picker")
            try expect(shown() == [combined], "Tool and MCP server intersect in the \(route) calendar")
            let tool = try await find(host, "timeline-ai-tool-picker")
            let server = try await find(host, "timeline-mcp-server-picker")
            try expect(tool.textValue == "Claude" && server.textValue == "figma",
                       "The open calendar shows both active filter values")
            try expect(nodes(host).contains { $0.label == "Clear AI filters" && $0.press() },
                       "Clear AI filters is available in the open calendar popover")
            await settle()
            try expect(!state.timelineAIWorkFilter.isActive && shown() == start,
                       "Clear restores every previous calendar card at \(width) points")
            window.contentView = nil
        }
    }

    private static func run() async throws {
        try checkMidnightTransitions()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        calendar.firstWeekday = 2
        let leap = calendar.date(from: DateComponents(year: 2024, month: 2, day: 1))!
        let cells = TimelineCalendarLayout.cells(in: leap, calendar: calendar)
        try expect(cells.count == 35 && cells.compactMap { $0 }.count == 29, "Leap month fits its five occupied weeks without a blank row")
        try expect(cells.firstIndex(where: { $0 != nil }) == 3, "Grid honors Monday as local week start")
        try expect(TimelineCalendarLayout.weekdays(calendar: calendar).first == calendar.shortStandaloneWeekdaySymbols[1],
                   "Weekday headings follow calendar firstWeekday")
        let clock = calendar.date(from: DateComponents(year: 2024, month: 3, day: 8, hour: 15, minute: 42))!
        let afterDST = calendar.date(from: DateComponents(year: 2024, month: 3, day: 11))!
        let moved = DaBinDateField.replacingDay(in: clock, with: afterDST, calendar: calendar)
        try expect(calendar.isDate(moved, inSameDayAs: afterDST) && calendar.component(.hour, from: moved) == 15
                   && calendar.component(.minute, from: moved) == 42, "Calendar edits keep the deadline's local time across DST")
        try expect(DaBinDateField.replacingDay(in: clock, with: clock, calendar: calendar) == clock,
                   "Selecting the currently edited civil day does not alter its timestamp")
        let march = calendar.date(from: DateComponents(year: 2024, month: 3, day: 1))!
        let marchDays = TimelineCalendarLayout.cells(in: march, calendar: calendar).compactMap { $0 }
        try expect(marchDays.count == 31 && Set(marchDays).count == 31,
                   "DST month has one cell per local calendar day")
        try expect(marchDays.allSatisfy { calendar.component(.hour, from: $0) == 0 }, "DST preserves midnight dates")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBinCalendar-\(UUID())")
        let suite = "DaBinCalendar.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let store = try CaptureStore(root: root)
        let previews = PreviewService(store: store)
        defer { previews.cancelNetwork() }
        let state = AppState(store: store, previews: previews,
            reminders: ReminderService(store: store, client: CalendarReminderClient()))
        let local = Calendar.current
        func day(_ value: Int) -> Date { local.date(from: DateComponents(year: 2025, month: 3, day: value))! }
        for value in [1, 5, 15] { _ = try store.capture(text: "Calendar fixture \(value)", at: day(value)) }
        state.selectWeeklyDay(day(15)); state.openWeekly()
        let original = state.weeklyDays
        var dismissals = 0
        let view = NSHostingView(rootView: TimelineCalendarPicker(state: state, weekly: true) { dismissals += 1 }
            .environment(\.daBinAccent, Color.purple).preferredColorScheme(.dark))
        view.frame = NSRect(x: 0, y: 0, width: 308, height: 500)
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 308, height: 500),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view; window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        await settle()
        let accessibility = await Task.detached {
            let app = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
            AXUIElementSetMessagingTimeout(app, 3)
            var windows: CFTypeRef?
            return AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows)
        }.value
        try expect(accessibility == .success, "Native calendar exposes its own accessibility hierarchy")
        let initial = try await find(view, "calendar-selection-count")
        try expect(initial.textValue == "7 of 7 days selected", "Calendar communicates the seven-day cap (label=\(initial.label), value=\(initial.textValue), role=\(initial.role), stateDays=\(state.weeklyDays.count))")
        let cell = try await find(view, "calendar-day-2025-03-15")
        try expect(cell.frame.width >= 36 && cell.frame.height >= 36, "Date controls have 36-point native targets")
        try await press(view, "calendar-clear")
        try expect(state.weeklyDays == original && dismissals == 0, "Draft selection does not resize or change the live week")
        try await press(view, "calendar-day-2025-03-01")
        try await press(view, "calendar-day-2025-03-03")
        try await press(view, "calendar-day-2025-03-05")
        try render(view, "calendar-selected-dark")
        try await press(view, "calendar-apply")
        try expect(dismissals == 1 && state.weeklyDays == [day(1), day(3), day(5)], "Apply commits exactly the chosen nonconsecutive days")
        try expect(state.weeklyVisibleDays == [day(1), day(5)], "Applying selected dates renders only populated columns while retaining the empty selected date")
        try expect(state.weeklyActiveDays == [day(1), day(5)], "The active-day count includes only chosen populated dates")
        for value in [7, 9, 11, 13] { try await press(view, "calendar-day-2025-03-\(String(format: "%02d", value))") }
        let atCap = try await find(view, "calendar-selection-count")
        try expect(atCap.textValue == "7 of 7 days selected", "Seven additions reach the cap")
        let eighth = try await find(view, "calendar-day-2025-03-15")
        _ = eighth.press(); await settle()
        let stillCapped = try await find(view, "calendar-selection-count")
        try expect(stillCapped.textValue == "7 of 7 days selected", "An eighth date cannot enter the selection")
        try await press(view, "calendar-cancel")
        try expect(state.weeklyDays == [day(1), day(3), day(5)], "Cancel preserves the previously applied week")
        let pickerSize = view.frame
        for (style, expectedHint) in [
            (WorkspaceStyle.bubble, "3 days selected · 2 with saved captures"),
            (.classic, "2 days have activity · empty days stay hidden")
        ] {
            let picker = NSHostingView(rootView: TimelineCalendarPicker(state: state, weekly: true) {}
                .environment(\.daBinWorkspaceStyle, style))
            window.contentView = picker
            picker.frame = pickerSize
            await settle()
            try expect(nodes(picker).contains { $0.textValue == expectedHint || $0.label == expectedHint },
                       "The \(style.title) calendar explains its own behavior for an empty selected day")
        }
        window.contentView = view
        view.frame = pickerSize
        await settle()
        try await press(view, "calendar-previous-month")
        _ = try await find(view, "calendar-day-2025-02-28")
        try await press(view, "calendar-next-month")
        try await press(view, "calendar-today")
        try await press(view, "calendar-apply")
        try expect(state.weeklyDays.count == 7 && local.isDateInToday(state.weeklyDays.last!) && !state.isCustomWeekSelection,
                   "Last 7 days restores the rolling current week")

        let daily = NSHostingView(rootView: TimelineCalendarPicker(state: state, weekly: false) { dismissals += 1 }
            .environment(\.daBinAccent, Color.purple).preferredColorScheme(.light))
        window.contentView = daily; daily.frame = view.frame; await settle()
        try expect(!nodes(daily).contains { $0.identifier == "calendar-apply" }, "Daily mode does not require an extra Apply step")
        try render(daily, "calendar-daily-light")
        try await press(daily, "calendar-today")
        try expect(state.route == .daily && local.isDateInToday(state.selectedDay), "Daily Today opens the date immediately")
        let keyboardWindow = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 460, height: 570),
                                      styleMask: [.titled, .closable], backing: .buffered, defer: false)
        keyboardWindow.title = "DaBin calendar keyboard QA"
        keyboardWindow.isReleasedWhenClosed = false
        defer { keyboardWindow.orderOut(nil); keyboardWindow.close() }
        NSApp.activate(ignoringOtherApps: true)
        for style in [WorkspaceStyle.classic, .bubble] {
            var deadline = local.date(bySettingHour: 16, minute: 35, second: 0, of: day(30))!
            let input = NSHostingView(rootView: DaBinDateField(title: "Finish by", selection: Binding(
                get: { deadline }, set: { deadline = $0 }), id: "test-deadline", includesTime: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .daBinBubbleMenuHost().environment(\.daBinWorkspaceStyle, style))
            keyboardWindow.contentView = input
            keyboardWindow.makeKeyAndOrderFront(nil)
            await settle()
            let controls = nodes(input)
            let triggers = controls.filter { $0.identifier == "test-deadline" && $0.role == "AXButton" }
            try expect(triggers.count == 1 && triggers[0].label == "Choose date for Finish by" && !triggers[0].textValue.isEmpty,
                       "\(style.title) exposes one date action with its current value for VoiceOver")
            let nativeTimes = controls.compactMap { $0.object as? NSDatePicker }.filter { !$0.isHiddenOrHasHiddenAncestor }
            try expect(nativeTimes.count == 1 && nativeTimes[0].datePickerElements.intersection(.yearMonthDay).isEmpty,
                       "\(style.title) keeps the editable deadline time and removes all system date segments")
            try await press(input, "test-deadline")
            let roots: [NSView] = [input] + NSApp.windows.filter { $0 !== keyboardWindow && $0.isVisible }.compactMap(\.contentView)
            guard let popup = roots.first(where: { nodes($0).contains { $0.identifier == "field-date-picker" } }) else {
                throw NSError(domain: "TimelineCalendarTests", code: 3,
                              userInfo: [NSLocalizedDescriptionKey: "\(style.title) did not present the themed calendar"])
            }
            try expect(!nodes(popup).contains { $0.identifier == "project-date-mode-week" || $0.identifier == "project-date-any" },
                       "A deadline calendar offers single-day actions")
            try await press(popup, "project-calendar-next")
            try await press(popup, "project-calendar-day-2025-04-02")
            try expect(local.component(.day, from: deadline) == 2 && local.component(.month, from: deadline) == 4
                       && local.component(.hour, from: deadline) == 16 && local.component(.minute, from: deadline) == 35,
                       "Choosing a deadline in the next month retains its local time")
            let nextDay = local.date(byAdding: .day, value: 1, to: deadline)!
            try await press(input, "test-deadline")
            try await postCalendarKey(124, String(UnicodeScalar(0xF703)!), modifiers: [.function, .numericPad], owning: keyboardWindow)
            try await postCalendarKey(49, " ", owning: keyboardWindow)
            try expect(deadline == nextDay, "\(style.title) Right and Space choose the next day with its existing time")
            try await press(input, "test-deadline")
            try await postCalendarKey(53, "\u{1b}", owning: keyboardWindow)
            let calendarRemains = NSApp.windows.filter(\.isVisible).compactMap(\.contentView).contains {
                nodes($0).contains { $0.identifier == "field-date-picker" }
            }
            try expect(!calendarRemains && deadline == nextDay && keyboardWindow.isVisible,
                       "\(style.title) Escape closes just the calendar without committing a date")
        }
        try await checkAIWorkFilters(state: state, defaults: defaults, window: keyboardWindow)
        print("PASS: Timeline calendar \(checks) checks passed")
    }
}
