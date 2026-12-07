import SwiftUI

/// A preview keeps selections across pages and filters. Import uses only selected
/// names in the current results, including earlier pages of the same search.
struct AIExportFileSelection {
    static let pageSize = 5
    private(set) var files: [String]
    private(set) var matches: [String]
    private(set) var query = ""
    private(set) var page = 0
    private(set) var selected = Set<String>()

    init(files: [String]) {
        self.files = files
        matches = files
    }

    var pageCount: Int { max(1, (matches.count + Self.pageSize - 1) / Self.pageSize) }
    var pageFiles: ArraySlice<String> {
        let start = page * Self.pageSize
        return matches[start..<min(start + Self.pageSize, matches.count)]
    }
    var selectedMatches: [String] { matches.filter(selected.contains) }

    mutating func updateQuery(_ newValue: String) {
        query = newValue
        page = 0
        filter()
    }

    mutating func refresh(_ newFiles: [String]) {
        files = newFiles
        selected.formIntersection(newFiles)
        filter()
    }

    mutating func movePage(by step: Int) { page = max(0, min(page + step, pageCount - 1)) }

    mutating func setSelected(_ name: String, _ value: Bool) {
        if value { selected.insert(name) } else { selected.remove(name) }
    }

    mutating func togglePageSelection() {
        if pageFiles.allSatisfy(selected.contains) { selected.subtract(pageFiles) }
        else { selected.formUnion(pageFiles) }
    }

    mutating func finishedImport(_ names: [String]) { selected.subtract(names) }

    private mutating func filter() {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        matches = term.isEmpty ? files : files.filter { $0.localizedStandardContains(term) }
        page = min(page, pageCount - 1)
    }
}

struct AIExportFileSelectionView: View {
    @Binding var selection: AIExportFileSelection
    let providerID: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if selection.files.count > AIExportFileSelection.pageSize || !selection.query.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Palette.muted)
                    TextField("Filter filenames", text: Binding(get: { selection.query }, set: { selection.updateQuery($0) }))
                        .textFieldStyle(.plain).daBinFont(12)
                        .accessibilityLabel("Filter export filenames")
                        .accessibilityIdentifier("ai-tool-file-filter-" + providerID)
                    if !selection.query.isEmpty {
                        Button { selection.updateQuery("") } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(Palette.muted)
                            .accessibilityLabel("Clear filename filter")
                            .accessibilityIdentifier("ai-tool-clear-file-filter-" + providerID)
                    }
                }
                .padding(6).background(Palette.surface, in: RoundedRectangle(cornerRadius: 6))
            }
            if selection.matches.isEmpty {
                Text(selection.files.isEmpty ? "This folder has no supported exports yet." : "No files match this search.")
                    .daBinFont(12).foregroundStyle(Palette.muted)
            } else {
                ForEach(selection.pageFiles, id: \.self) { name in
                    Toggle(isOn: Binding(get: { selection.selected.contains(name) }, set: { selection.setSelected(name, $0) })) {
                        Text(verbatim: name).lineLimit(1).truncationMode(.middle)
                    }
                    .toggleStyle(.checkbox).daBinFont(12).help(name)
                    .accessibilityIdentifier("ai-tool-preview-file-" + providerID + "-" + name)
                }
                if selection.matches.count > 1 {
                    HStack(spacing: 6) {
                        Button(selection.pageFiles.allSatisfy(selection.selected.contains) ? "Clear shown" : "Select shown") {
                            selection.togglePageSelection()
                        }
                        .buttonStyle(.link).accessibilityIdentifier("ai-tool-select-page-" + providerID)
                        Spacer(minLength: 2)
                        if selection.pageCount > 1 {
                            pageButton(-1)
                            Text("\(selection.pageFiles.startIndex + 1)–\(selection.pageFiles.endIndex) of \(selection.matches.count)")
                                .daBinFont(11).foregroundStyle(Palette.muted).monospacedDigit()
                            pageButton(1)
                        }
                    }
                }
            }
            let hiddenCount = selection.selected.count - selection.selectedMatches.count
            if hiddenCount > 0 {
                Text("\(hiddenCount) selected outside this filter. Clear the filter to include \(hiddenCount == 1 ? "it" : "them").")
                    .daBinFont(11).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func pageButton(_ step: Int) -> some View {
        Button { selection.movePage(by: step) } label: {
            Image(systemName: step < 0 ? "chevron.left" : "chevron.right")
        }
        .buttonStyle(DaBinActionButtonStyle(iconOnly: true, compact: true))
        .disabled(step < 0 ? selection.page == 0 : selection.page == selection.pageCount - 1)
        .accessibilityLabel(step < 0 ? "Previous files" : "Next files")
        .accessibilityIdentifier("ai-tool-files-" + (step < 0 ? "previous-" : "next-") + providerID)
    }
}
