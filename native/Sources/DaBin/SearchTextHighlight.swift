import AppKit
import SwiftUI

/// Highlight original grapheme ranges; folding must never change saved text,
/// displayed spelling, or the offsets used for composed characters.
enum SearchTextHighlight {
    static func ranges(in text: String, terms: [String]) -> [NSRange] {
        guard !text.isEmpty else { return [] }
        let source = text as NSString
        var matches: [NSRange] = []
        for term in Set(terms.filter { !$0.isEmpty }).prefix(32) {
            var start = 0
            while start < source.length {
                let range = source.range(of: term, options: [.caseInsensitive, .diacriticInsensitive],
                    range: NSRange(location: start, length: source.length - start),
                    locale: Locale(identifier: "en_US_POSIX"))
                guard range.location != NSNotFound, range.length > 0 else { break }
                matches.append(source.rangeOfComposedCharacterSequences(for: range))
                start = NSMaxRange(range)
                if matches.count >= 512 { break }
            }
            if matches.count >= 512 { break }
        }
        var merged: [NSRange] = []
        for range in matches.sorted(by: { $0.location == $1.location ? $0.length > $1.length : $0.location < $1.location }) {
            if let previous = merged.last, range.location <= NSMaxRange(previous) {
                merged[merged.count - 1] = NSUnionRange(previous, range)
            } else { merged.append(range) }
        }
        return merged
    }

    @MainActor static func attributed(_ text: String, terms: [String], hex: String) -> AttributedString {
        var result = AttributedString(text)
        let normalized = ThemeSettings.normalizedHex(hex) ?? ThemeSettings.defaultSearchHighlightHex
        for match in ranges(in: text, terms: terms) {
            guard let range = Range(match, in: text),
                  let start = AttributedString.Index(range.lowerBound, within: result),
                  let end = AttributedString.Index(range.upperBound, within: result) else { continue }
            var attributes = AttributeContainer()
            attributes[AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self] = ThemeSettings.color(for: normalized)
            attributes[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = Color(nsColor: ProjectColorChoice.textColor(for: normalized))
            result[start..<end].mergeAttributes(attributes)
        }
        return result
    }
}

private struct SearchTermsKey: EnvironmentKey { static let defaultValue: [String] = [] }
private struct SearchHighlightColorKey: EnvironmentKey {
    static let defaultValue = ThemeSettings.defaultSearchHighlightHex
}

extension EnvironmentValues {
    var daBinSearchTerms: [String] {
        get { self[SearchTermsKey.self] }
        set { self[SearchTermsKey.self] = newValue }
    }
    var daBinSearchHighlightHex: String {
        get { self[SearchHighlightColorKey.self] }
        set { self[SearchHighlightColorKey.self] = newValue }
    }
}

@MainActor struct SearchHighlightText: View {
    let text: String
    @Environment(\.daBinSearchTerms) private var terms
    @Environment(\.daBinSearchHighlightHex) private var hex

    init(_ text: String) { self.text = text }

    var body: some View {
        if terms.isEmpty { Text(verbatim: text) }
        else { Text(SearchTextHighlight.attributed(text, terms: terms, hex: hex)) }
    }
}
