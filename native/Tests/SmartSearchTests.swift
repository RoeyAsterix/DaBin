import AppKit
import Foundation
import SwiftUI

@main struct SmartSearchTests {
    @MainActor private static var checks = 0
    @MainActor private static func expect(_ value: @autoclosure () -> Bool, _ message: String = "Expectation failed") {
        checks += 1
        if !value() { fatalError("SmartSearchTests check \(checks): \(message)") }
    }
    @MainActor static func main() throws {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!; calendar.firstWeekday = 2
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 12))!
        let parsed = SmartSearchQuery("launch brief pdf last week", now: now, calendar: calendar)
        expect(parsed.matchingTerms == ["launch", "brief"] && parsed.type == .pdfs)
        expect(parsed.date.includes(captureDay: "2026-11-30") && parsed.date.includes(captureDay: "2026-12-06"))
        expect(!parsed.date.includes(captureDay: "2026-12-07") && parsed.facets.count == 2)
        expect(SmartSearchQuery("first \"middle phrase\" last").matchingTerms == ["first", "middle phrase", "last"])
        expect(SmartSearchQuery(String(repeating: "👩🏽‍💻",count: 4_100)).queryWasLimited)
        let quoted = SmartSearchQuery(#""last week" "pdf" café"#, now: now, calendar: calendar)
        expect(quoted.facets.isEmpty && Set(quoted.matchingTerms) == Set(["last week","pdf","cafe"]))
        expect(SmartSearchQuery("images in:Design Studio", projects: ["Design", "Design Studio"]).project == "Design Studio")
        let emoji = SmartSearchQuery("👩🏽‍💻 résumé images yesterday", now: now, calendar: calendar)
        expect(emoji.matchingTerms == ["👩🏽‍💻", "resume"] && emoji.facets.count == 2)
        for facet in emoji.facets {
            let removed = SmartSearchQuery(emoji.removing(facet), now: now, calendar: calendar)
            expect(!removed.facets.contains { $0.id == facet.id })
            expect(removed.matchingTerms == emoji.matchingTerms)
        }
        expect(SmartSearchRanking.score(title: "Launch brief", filename: "", terms: ["launch","brief"]) > SmartSearchRanking.score(title: "Notes about launch", filename: "brief.txt", terms: ["launch","brief"]))
        expect(SmartSearchRanking.relevanceScore(metadataScore: 0) > SmartSearchRanking.relevanceScore(metadataScore: 0, visualSimilarity: 0.99), "Literal matches must outrank approximate visual matches")
        expect(SmartSearchRanking.relevanceScore(metadataScore: 0, visualSimilarity: 0.8) > SmartSearchRanking.relevanceScore(metadataScore: 0, visualSimilarity: 0.4), "Visual results must preserve similarity order")
        expect(SmartSearchRanking.suggestion(terms: ["launhc"], vocabulary: ["launch brief"]) == "launch")
        expect(SmartSearchRanking.suggestion(terms: ["coat"], vocabulary: ["cost", "boat"]) == nil, "Ambiguous edits must not pick an arbitrary word")
        expect(SmartSearchRanking.suggestion(terms: ["launch"], vocabulary: ["launch"]) == nil)
        let phraseCapture = Capture(capturedAt: now, kind: .text, originalText: "a launch brief with a café and 👩🏽‍💻",
            title: "notes", captureDay: "2026-12-07")
        expect(CaptureSearch.groups(captures: [phraseCapture], query: "", filter: .all,
            includeContext: false, includeEmptyQuery: true, terms: ["launch brief"]).first?.entries.count == 1)
        expect(CaptureSearch.groups(captures: [phraseCapture], query: "", filter: .all,
            includeContext: false, includeEmptyQuery: true, terms: ["brief launch"]).isEmpty)
        let text = "Café cafe\u{301} 👩🏽‍💻 résumé"
        let ranges = SearchTextHighlight.ranges(in: text, terms: ["cafe", "resume", "👩"])
        let matched = ranges.map { (text as NSString).substring(with: $0) }
        expect(matched == ["Café", "cafe\u{301}", "👩🏽‍💻", "résumé"])
        expect(SearchTextHighlight.ranges(in: "banana", terms: ["ana","banana"]) == [NSRange(location: 0,length: 6)])
        expect(SearchTextHighlight.ranges(in: text, terms: []).isEmpty)
        let suite = "DaBin.SmartSearchTests."+UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!; defer { defaults.removePersistentDomain(forName: suite) }
        let theme = ThemeSettings(defaults: defaults, systemDarkMode: false, offersBubbleStyle: false)
        expect(theme.searchHighlightHex == ThemeSettings.defaultSearchHighlightHex)
        expect(theme.setSearchHighlightHex("#44ccff") && theme.searchHighlightHex == "44CCFF")
        let saved = try theme.saveCurrentTheme(named: "Search test")
        theme.setSearchHighlightHex("000000"); try theme.selectSavedTheme(id: saved.id)
        expect(theme.searchHighlightHex == "44CCFF")
        expect(ThemeSettings(defaults: defaults, systemDarkMode: true, offersBubbleStyle: false).searchHighlightHex == "44CCFF")
        let legacy = Data(#"{"style":"classic","hex":"6D5387","darkModeEnabled":false,"boardOpacity":1,"textSize":100}"#.utf8)
        let restored = try JSONDecoder().decode(ThemeAppearanceSnapshot.self, from: legacy)
        expect(restored.searchHighlightHex == ThemeSettings.defaultSearchHighlightHex)
        for hex in ["000000","FFFFFF","44CCFF","F0CC64","8A2BE2"] {
            let highlighted = SearchTextHighlight.attributed("match", terms: ["match"], hex: hex)
            expect(String(highlighted.characters) == "match")
            let attributes = highlighted.runs.first!.attributes
            expect(attributes[AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self] == ThemeSettings.color(for: hex), "The chosen highlight background must be present")
            expect(attributes[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] != nil, "The contrasting foreground must be present")
        }
        print("PASS: SmartSearchTests grammar, calendar boundaries, literal phrases, ranking, explicit spelling, Unicode highlights, persistence and legacy theme migration")
    }
}
