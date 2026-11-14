// Compile with: xcrun swiftc -parse-as-library NativeListSearchRepro.swift -o NativeListSearchRepro
// Run the executable from a logged-in macOS session. It never becomes active or key.
import AppKit
import SwiftUI

@MainActor
private final class Results: ObservableObject {
    @Published var query = "atlas"
    let items = [
        "atlas fictional note", "nebula fictional note", "fictional capture zero",
        "fictional capture one", "fictional task zero", "fictional task one"
    ]
    var matches: [String] {
        query.isEmpty ? items : items.filter { $0.contains(query) }
    }
}

@MainActor
private struct ResultList: View {
    @ObservedObject var results: Results

    var body: some View {
        List(results.matches, id: \.self) { title in
            VStack(alignment: .leading) {
                Text(title).font(.headline)
                Text(title).padding(.vertical, title.contains("task") ? 12 : 24)
                if title.contains("task") { Text("Due date") }
            }
        }.listStyle(.plain)
    }
}

@MainActor
private final class BackgroundPanel: NSPanel {
    override var canBecomeMain: Bool { false }
    override var canBecomeKey: Bool { false }
}

@main @MainActor
struct NativeListSearchRepro {
    private static func table(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        return view.subviews.lazy.compactMap { table(in: $0) }.first
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let results = Results()
        let host = NSHostingView(rootView: ResultList(results: results))
        let frame = NSRect(x: -40_000, y: -40_000, width: 600, height: 475)
        let panel = BackgroundPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.alphaValue = 0
        panel.contentView = host
        panel.setFrameOrigin(frame.origin)
        panel.orderBack(nil)
        defer { panel.contentView = nil; panel.close() }

        var checks = 0
        for _ in 0..<10 {
            for query in ["a", "nebula", "fictional", "atlas"] {
                results.query = query
                try await Task.sleep(for: .milliseconds(100))
                guard table(in: host)?.numberOfRows == results.matches.count else {
                    throw NSError(domain: "SearchListReproduction", code: 1)
                }
                checks += 1
            }
        }
        print("Verified \(checks) native result counts. App active \(NSApp.isActive), panel key \(panel.isKeyWindow).")
    }
}
