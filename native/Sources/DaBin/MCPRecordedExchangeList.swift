import SwiftUI

@MainActor
struct MCPRecordedExchangeList: View {
    let exchanges: MCPRecordedExchanges
    let project: String?
    let open: (UUID) -> Void
    @State private var query = ""
    @State private var visibleSame = 3
    @State private var visibleOthers = 3

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let same = term.isEmpty ? exchanges.sameSource : exchanges.sameSource.filter { $0.matches(term) }
        let others = term.isEmpty ? exchanges.otherSources : exchanges.otherSources.filter { $0.matches(term) }
        VStack(alignment: .leading, spacing: 8) {
            if exchanges.count > 3 || !query.isEmpty {
                TextField("Find a saved exchange", text: $query)
                    .textFieldStyle(.roundedBorder).accessibilityLabel("Find a saved exchange")
                    .accessibilityIdentifier("mcp-find-exchange")
            }
            if same.isEmpty && others.isEmpty {
                Text(term.isEmpty ? "No saved exchange mentions this server in " + (project ?? "your projects") + "."
                     : "No matching exchanges.")
                    .daBinFont(12).foregroundStyle(Palette.muted).accessibilityIdentifier("mcp-no-recorded-use")
            }
            if !same.isEmpty {
                group(same, title: "Recorded in " + same[0].source, limit: $visibleSame,
                      identifier: "mcp-recorded-use", primary: same[0].id)
            }
            if !others.isEmpty {
                group(others, title: "Same server name in other apps", limit: $visibleOthers,
                      identifier: "mcp-matching-name", primary: same.isEmpty ? others[0].id : nil)
            }
        }
        .onChange(of: query) { _, _ in visibleSame = 3; visibleOthers = 3 }
    }

    private func group(_ results: [MCPRecordedExchanges.Exchange], title: String, limit: Binding<Int>,
                       identifier: String, primary: UUID?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: title + " · " + String(results.count))
                .daBinFont(12, weight: .semibold).foregroundStyle(Palette.muted)
                .accessibilityAddTraits(.isHeader).accessibilityIdentifier(identifier)
            ForEach(results.prefix(limit.wrappedValue)) { item in
                Button { open(item.id) } label: {
                    HStack(alignment: .center, spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: item.title).daBinFont(13, weight: .semibold).lineLimit(2)
                            if !item.prompt.isEmpty && item.prompt != item.title {
                                Text(verbatim: String(item.prompt.prefix(220))).daBinFont(12).lineLimit(2)
                            }
                            Text(verbatim: [item.source, item.project ?? "Unfiled",
                                item.date.formatted(date: .abbreviated, time: .shortened)].joined(separator: " · "))
                                .daBinFont(11).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 2)
                        Image(systemName: "chevron.right").font(.caption2).accessibilityHidden(true)
                    }
                    .padding(7).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.soft.opacity(0.65), in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Open this saved exchange")
                .accessibilityIdentifier(item.id == primary ? "mcp-open-exchange" : "mcp-open-exchange-" + item.id.uuidString)
            }
            if results.count > limit.wrappedValue {
                Button("Show more exchanges") { limit.wrappedValue += 6 }
                    .buttonStyle(.link).accessibilityLabel("Show more exchanges, " + title)
                    .accessibilityIdentifier(identifier + "-more")
            }
        }
    }
}
