import SwiftUI

/// One source directory and its existing setup controls. Compact windows keep a
/// single outer Settings scroll; wide windows put the next action beside its tool.
struct AIToolDiscoveryLayout<Directory: View, Detail: View>: View {
    @ViewBuilder let directory: (Bool) -> Directory
    @ViewBuilder let detail: () -> Detail

    @State private var width: CGFloat = 0

    var body: some View {
        let sidebar = width >= 620
        let layout = sidebar ? AnyLayout(HStackLayout(alignment: .top, spacing: 14))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
        // AnyLayout preserves the import preview's state while the window crosses
        // the breakpoint; conditional HStack/VStack branches would recreate it.
        layout {
            directory(sidebar).frame(width: sidebar ? 218 : nil, alignment: .topLeading)
            detail().frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background {
            GeometryReader { geometry in
                Color.clear.preference(key: AIToolDiscoveryWidth.self, value: geometry.size.width)
            }
        }
        .onPreferenceChange(AIToolDiscoveryWidth.self) { width = $0 }
    }
}

private struct AIToolDiscoveryWidth: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
