import Foundation

/// The saved link is the destination. Hosts, query parameters and fragments are
/// never rewritten to construct a thumbnail URL or to open a different revision.
struct GoogleWorkspaceFile: Equatable, Sendable {
    enum Product: String, Sendable {
        case docs = "document"
        case sheets = "spreadsheets"
        case slides = "presentation"

        var displayName: String {
            switch self {
            case .docs: "Google Docs"
            case .sheets: "Google Sheets"
            case .slides: "Google Slides"
            }
        }

        init?(shortcutName: String) {
            switch (shortcutName as NSString).pathExtension.lowercased() {
            case "gdoc": self = .docs
            case "gsheet": self = .sheets
            case "gslides": self = .slides
            default: return nil
            }
        }
    }

    let product: Product
    let url: URL?

    @MainActor init?(capture: Capture) {
        // AI outputs retain their own exact-version and retention workflow.
        guard capture.aiWork == nil else { return nil }
        if capture.kind == .link, let raw = capture.originalURL, let url = URL(string: raw) {
            self.init(url: url)
        } else if let name = capture.originalFilename, let product = Product(shortcutName: name) {
            self.init(product: product, url: nil)
        } else {
            return nil
        }
    }

    private init(product: Product, url: URL?) {
        self.product = product
        self.url = url
    }

    init?(url: URL) {
        guard let parts = Self.webComponents(url), parts.host?.lowercased() == "docs.google.com" else { return nil }
        guard !parts.percentEncodedPath.contains("//") else { return nil }
        var path = parts.percentEncodedPath.split(separator: "/")[...]
        if path.first == "a" {
            guard let tenant = path.dropFirst().first, tenant.contains("."),
                  tenant.split(separator: ".", omittingEmptySubsequences: false).allSatisfy(Self.validID) else { return nil }
            path = path.dropFirst(2)
        }
        guard let segment = path.first, let product = Product(rawValue: String(segment)) else { return nil }
        path = path.dropFirst()
        if path.first == "u" {
            guard let index = path.dropFirst().first, !index.isEmpty,
                  index.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            path = path.dropFirst(2)
        }
        guard path.first == "d" else { return nil }
        path = path.dropFirst()
        // Published files insert /e/ before their publication ID.
        if path.first == "e", path.count >= 3 { path = path.dropFirst() }
        guard let id = path.first, Self.validID(id) else { return nil }
        let action = path.dropFirst()
        guard action.isEmpty || (action.count == 1 && action.first.map { Self.viewerActions.contains(String($0)) } == true) else { return nil }
        self.init(product: product, url: url)
    }

    private static let viewerActions: Set<String> = [
        "edit", "view", "preview", "present", "pub", "pubhtml", "embed", "htmlview", "mobilebasic",
        "copy", "template", "templatepreview",
    ]

    private static func webComponents(_ url: URL) -> URLComponents? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443 else { return nil }
        return parts
    }

    private static func validID(_ id: Substring) -> Bool {
        !id.isEmpty && id.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }

    /// Some Drive for desktop shortcuts store a Drive file URL instead of an
    /// editor URL. Only a typed, preserved shortcut supplies the product here.
    private static func isDriveFileURL(_ url: URL) -> Bool {
        guard let parts = webComponents(url), let host = parts.host?.lowercased(),
              ["drive.google.com", "docs.google.com"].contains(host) else { return false }
        let path = parts.percentEncodedPath.split(separator: "/")
        if path == ["open"] {
            let ids = (parts.queryItems ?? []).filter { $0.name == "id" }
            return ids.count == 1 && ids[0].value.map { validID($0[...]) } == true
        }
        return host == "drive.google.com" && (path.count == 3 || (path.count == 4 && path[3] == "view"))
            && path[0] == "file" && path[1] == "d" && validID(path[2])
    }

    @MainActor func destination(store: CaptureStore, capture: Capture) async -> URL? {
        guard GoogleWorkspaceFile(capture: capture) == self else { return nil }
        if let url { return url }
        guard let file = CapturePreviewFileReference.original(store: store, capture: capture) else { return nil }
        return await shortcutDestination(file)
    }

    private func shortcutDestination(_ file: CapturePreviewFileReference) async -> URL? {
        guard let local = await CapturePreviewImageCache.shared.resolvedURL(for: file),
              !Task.isCancelled,
              let bytes = try? LocalMetadataReader.read(local, maximumBytes: 64 * 1024),
              let shortcut = try? JSONDecoder().decode(Shortcut.self, from: bytes),
              let url = URL(string: shortcut.url) else { return nil }
        guard GoogleWorkspaceFile(url: url)?.product == product || Self.isDriveFileURL(url) else { return nil }
        return url
    }

    private struct Shortcut: Decodable { let url: String }
}
