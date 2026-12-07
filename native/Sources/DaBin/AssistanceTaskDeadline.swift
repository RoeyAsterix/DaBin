import Foundation

/// Only offer a single explicitly stated deadline with a written year. The reviewer decides whether to use it.
enum AssistanceTaskDeadline {
    private static let pattern = try! NSRegularExpression(pattern:
        #"(?i)\b(?:by|due(?:\s+on)?|deadline(?:\s+(?:is|on))?)(?:\s*:\s*|\s+)(?:(\d{4}-\d{2}-\d{2})|(\d{1,2}\s+[a-z]{3,9}\s+\d{4})|([a-z]{3,9}\s+\d{1,2},?\s+\d{4}))\b"#)

    static func stated(in evidence: String, timeZone: TimeZone = .current) -> Date? {
        let text = evidence as NSString
        let matches = pattern.matches(in: evidence, range: NSRange(location: 0, length: text.length))
        guard matches.count == 1, let match = matches.first else { return nil }
        let formats = [["yyyy-MM-dd"], ["d MMM yyyy", "d MMMM yyyy"], ["MMM d yyyy", "MMMM d yyyy"]]
        for (offset, options) in formats.enumerated() where match.range(at: offset + 1).location != NSNotFound {
            let value = text.substring(with: match.range(at: offset + 1)).replacingOccurrences(of: ",", with: "")
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = timeZone
            formatter.isLenient = false
            for format in options {
                formatter.dateFormat = format
                if let date = formatter.date(from: value), formatter.string(from: date).caseInsensitiveCompare(value) == .orderedSame {
                    return date
                }
            }
        }
        return nil
    }
}
