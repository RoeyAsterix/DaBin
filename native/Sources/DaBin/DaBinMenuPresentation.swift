import SwiftUI

extension View {
    /// The popover retains its system anchoring, outside-click dismissal and key
    /// loop. The content shares the window palette and a short entrance motion.
    func daBinPopover<Panel: View>(
        isPresented: Binding<Bool>, arrowEdge: Edge = .top,
        @ViewBuilder content: @escaping () -> Panel
    ) -> some View {
        popover(isPresented: isPresented, arrowEdge: arrowEdge) {
            DaBinPopoverSurface(content: content())
        }
    }
}

private struct DaBinPopoverSurface<Content: View>: View {
    let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed = false

    var body: some View {
        content
            .offset(y: revealed || reduceMotion ? 0 : -3)
            .opacity(revealed || reduceMotion ? 1 : 0.8)
            .background(Palette.surface)
            .presentationBackground(Palette.surface)
            .onAppear {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { revealed = true }
            }
    }
}

/// Each app-owned popup contains a visible section heading. Its prefix also
/// identifies our menus when SwiftUI materializes them in AppKit. This keeps
/// system editing, Services and menu-bar commands outside the styling boundary.
enum DaBinMenuHeading: String, CaseIterable {
    case capture = "Capture actions", task = "Task actions", project = "Project actions"
    case projectChoice = "Choose a project", grouping = "Group captures", filters = "Filter captures"
    case attachments = "Attachments", files = "Saved files", taskChoice = "Attach to task"
    case export = "Export and manage", timelineExport = "Timeline export", date = "Saved date"
    case source = "Source application", origin = "Capture origin", formatting = "Text and font"
    case paragraph = "Paragraphs and lists", color = "Text color", note = "Note actions"
    case reminder = "Snooze reminder", recurrence = "Repeat task", zoom = "Preview size"
    case day = "Choose a day", robot = "Robot home", corner = "Display corner"
    case shortcut = "Shortcut keys", retention = "Automatic cleanup", fileProject = "New notes go to"
    case robotActions = "Robot actions", selection = "Selection actions", ordering = "Project order"

    // A disabled heading carries no command and never becomes a selection.
    private static let prefix = "DaBin  ·  "
    var title: String { Self.prefix + rawValue }
    static func matches(_ title: String) -> Bool {
        title.hasPrefix(prefix) && Self(rawValue: String(title.dropFirst(prefix.count))) != nil
    }
}

struct DaBinChoiceMenu<Value: Hashable, Choices: View>: View {
    let title: String
    let heading: DaBinMenuHeading
    @Binding var selection: Value
    @ViewBuilder let choices: () -> Choices

    init(_ title: String, heading: DaBinMenuHeading, selection: Binding<Value>,
         @ViewBuilder choices: @escaping () -> Choices) {
        self.title = title
        self.heading = heading
        self._selection = selection
        self.choices = choices
    }

    var body: some View {
        Picker(title, selection: $selection) {
            Section(heading.title) { choices() }
        }.pickerStyle(.menu)
    }
}

struct DaBinMenu<Content: View, Trigger: View>: View {
    let heading: DaBinMenuHeading
    @ViewBuilder let content: () -> Content
    @ViewBuilder let label: () -> Trigger

    init(_ heading: DaBinMenuHeading, @ViewBuilder content: @escaping () -> Content,
         @ViewBuilder label: @escaping () -> Trigger) {
        self.heading = heading
        self.content = content
        self.label = label
    }

    var body: some View {
        Menu {
            Text(heading.title)
            content()
        } label: { label() }
    }
}

extension View {
    func daBinContextMenu<Items: View>(_ heading: DaBinMenuHeading,
                                       @ViewBuilder items: () -> Items) -> some View {
        contextMenu {
            Text(heading.title)
            items()
        }
    }

    /// Registers the observer only while an owned surface is mounted, once per
    /// presentation root regardless of the number of virtualized cards.
    func daBinMenuAppearance(_ theme: ThemeSettings) -> some View {
        modifier(DaBinMenuAppearance(theme: theme))
    }
}

private struct DaBinMenuAppearance: ViewModifier {
    @ObservedObject var theme: ThemeSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { note in
            guard let menu = note.object as? NSMenu, DaBinMenuArtwork.owns(menu) else { return }
            DaBinMenuArtwork.apply(to: menu, accent: ThemeSettings.accentNSColor(for: theme.selectedHex),
                                   dark: theme.darkModeEnabled, reduceMotion: reduceMotion)
        }
    }
}
