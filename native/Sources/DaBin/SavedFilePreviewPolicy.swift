import Foundation

/// A system thumbnail or Quick Look view is not proof that a webpage rendered.
/// Keep local HTML files as file details instead of showing an empty browser
/// canvas or resolving scripts, stylesheets and other external resources.
enum SavedFilePreviewPolicy {
    static func isHTML(filename: String?) -> Bool {
        guard let filename else { return false }
        return ["html", "htm", "xhtml"].contains((filename as NSString).pathExtension.lowercased())
    }

    static let htmlPreviewExplanation = "HTML webpages need a browser to display their content."
}
