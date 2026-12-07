import SwiftUI

/// Compact source-date filtering shared by manual AI imports. The field calendar
/// uses DaBin's theme and the same inclusive-day convention as the file importer.
@MainActor struct AIImportDatePicker: View {
    @Binding var selection: AIImportDates
    var allowsFuture = false
    let idPrefix: String
    var floatsInBoard = false
    var title = "Import dates"

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            BuddyActionFlow(spacing: 8) {
                Text(verbatim: title).daBinFont(12, weight: .semibold)
                DaBinChoiceMenu("Import date range", heading: .date,
                    selection: Binding(get: { selection.period }, set: { selection.select($0) }),
                    values: AIImportDates.Period.options(allowsFuture: allowsFuture),
                    symbol: "calendar", showsTitle: false) { selection.label(for: $0) }
                    .labelsHidden()
                    .accessibilityIdentifier(idPrefix + "-mode")
                if selection.period == .custom {
                    DaBinDateField(title: "From",
                        selection: Binding(get: { selection.since ?? .now }, set: { selection.setFirstDay($0) }),
                        id: idPrefix + "-from", floatsInBoard: floatsInBoard)
                    DaBinDateField(title: "Through",
                        selection: Binding(get: { selection.lastDay ?? .now }, set: { selection.setLastDay($0) }),
                        id: idPrefix + "-through", floatsInBoard: floatsInBoard)
                }
            }
            Text(selection.detail).daBinFont(11).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(idPrefix + "-detail")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(idPrefix)
    }
}
