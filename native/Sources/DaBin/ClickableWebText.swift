import SwiftUI

/// Treat text as inert and attach only detected HTTP(S) URLs. No fetch or preview runs here.
enum DetectedWebLinks {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func matches(_ text: String) -> [(NSRange, URL)] {
        guard text.contains(".") else { return [] }
        return detector?.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { result in
            guard let url = result.url, let range = Range(result.range, in: text),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil,
                  url.user == nil, url.password == nil else { return nil }
            // NSDataDetector can recognize domains inside unsupported URL schemes.
            let literal = text[range].lowercased()
            guard literal.hasPrefix("http://") || literal.hasPrefix("https://") || literal.hasPrefix("www.")
                || (!literal.contains("://") && (range.lowerBound == text.startIndex || text[text.index(before: range.lowerBound)] != "/"))
            else { return nil }
            return (result.range, url)
        } ?? []
    }

    static func urls(in texts: [String], limit: Int = 24) -> [URL] {
        guard limit > 0 else { return [] }
        var seen: Set<URL> = []
        var urls: [URL] = []
        for text in texts {
            for (_, url) in matches(text) where seen.insert(url).inserted {
                urls.append(url)
                if urls.count == limit { return urls }
            }
        }
        return urls
    }

    static func attributed(_ text: String) -> AttributedString? {
        let links = matches(text)
        guard !links.isEmpty else { return nil }
        var result = AttributedString()
        var cursor = text.startIndex
        for (range, url) in links {
            guard let range = Range(range, in: text) else { continue }
            result.append(AttributedString(text[cursor..<range.lowerBound]))
            var link = AttributedString(text[range])
            link[AttributeScopes.FoundationAttributes.LinkAttribute.self] = url
            result.append(link)
            cursor = range.upperBound
        }
        result.append(AttributedString(text[cursor...]))
        return result
    }
}

struct ClickableWebText: View {
    let text: String

    var body: some View {
        if let attributed = DetectedWebLinks.attributed(text) {
            Text(attributed)
        } else {
            Text(verbatim: text)
        }
    }
}
