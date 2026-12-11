import SwiftUI

struct AIToolSettingsDiscovery: Sendable {
    let scan: @Sendable () async throws -> [AIToolDiscoveryResult]
    let exportSuggestions: @Sendable () async throws -> [AIExportFolderSuggestion]
    let recommend: @Sendable ([AIToolDiscoveryResult]) async throws -> AIToolProvider?
    let identifyAdditional: @Sendable ([AIToolDiscoveryResult]) async throws -> [AIToolDiscoveryResult]

    init() {
        self.init(scan: { try await AIToolDiscovery.scan() },
                  recommend: { try await AIToolDiscovery.recommendedProvider(in: $0) },
                  identifyAdditional: { try await AIToolDiscovery.identifyAdditionalTools(excluding: $0) },
                  exportSuggestions: { try await AIToolExportDiscovery.defaultSuggestions() })
    }

    init(scan: @escaping @Sendable () async throws -> [AIToolDiscoveryResult],
         recommend: @escaping @Sendable ([AIToolDiscoveryResult]) async throws -> AIToolProvider?,
         identifyAdditional: @escaping @Sendable ([AIToolDiscoveryResult]) async throws -> [AIToolDiscoveryResult] = { _ in [] },
         exportSuggestions: @escaping @Sendable () async throws -> [AIExportFolderSuggestion] = { [] }) {
        self.exportSuggestions = exportSuggestions
        self.scan = scan
        self.recommend = recommend
        self.identifyAdditional = identifyAdditional
    }
}

@MainActor
final class AIToolSettingsResults: ObservableObject {
    @Published private(set) var tools: [AIToolDiscoveryResult] = []
    @Published private(set) var exportSuggestions: [AIExportFolderSuggestion] = []
    @Published private(set) var additional: [AIToolDiscoveryResult] = []
    @Published private(set) var identifying = false
    @Published private(set) var identificationRevision: Int?
    @Published private(set) var revision = 0
    @Published private(set) var checking = true
    @Published private(set) var scanFailed = false
    @Published private(set) var suggested: AIToolProvider?

    /// Confirmed source locations do not need optional model inference.
    var directSuggestion: AIToolProvider? { AIToolDiscovery.directSetup(in: tools) }

    private let maximumAge: Duration
    private var lastCheck: ContinuousClock.Instant?
    private var lastRefreshID: UUID?
    private var scanRequest = 0
    private var identificationRequest = 0
    private var recommendationRequest = 0
    private var recommendedFor: [AIToolProvider]?

    init(maximumAge: Duration = .seconds(60)) {
        self.maximumAge = maximumAge
    }

    func check(using discovery: AIToolSettingsDiscovery, refreshID: UUID? = nil) async {
        guard !Task.isCancelled else { return }
        let explicitRefresh = refreshID != nil && refreshID != lastRefreshID
        if !explicitRefresh, let lastCheck, lastCheck.duration(to: .now) < maximumAge { return }
        if let refreshID { lastRefreshID = refreshID }
        lastCheck = nil
        scanRequest += 1
        let request = scanRequest
        identificationRequest += 1
        recommendationRequest += 1
        recommendedFor = nil
        checking = true
        identifying = false
        identificationRevision = nil
        additional = []
        suggested = nil
        scanFailed = false
        // Export inspection can be slow on File Provider volumes. Make installed
        // tools actionable as soon as Launch Services has answered.
        async let folders = discovery.exportSuggestions()
        do {
            let found = try await discovery.scan()
            guard !Task.isCancelled, request == scanRequest else { return }
            tools = found
        } catch {
            guard !Task.isCancelled, request == scanRequest else { return }
            tools = []
            scanFailed = true
        }
        revision += 1
        checking = false
        let suggestions = try? await folders
        guard !Task.isCancelled, request == scanRequest else { return }
        exportSuggestions = suggestions ?? []
        if !scanFailed, suggestions != nil { lastCheck = .now }
    }

    func identify(using discovery: AIToolSettingsDiscovery, enabled: Bool, scanRevision: Int) async {
        guard !Task.isCancelled, revision == scanRevision else { return }
        guard enabled, !checking, !scanFailed else {
            identificationRequest += 1
            additional = []
            identificationRevision = nil
            identifying = false
            return
        }
        guard identificationRevision != scanRevision else { return }
        identificationRequest += 1
        let request = identificationRequest
        identifying = true
        let matches = (try? await discovery.identifyAdditional(tools)) ?? []
        guard !Task.isCancelled, request == identificationRequest, revision == scanRevision else { return }
        additional = matches.filter {
            if case .discovered = $0.id { return $0.applicationURL != nil }
            return false
        }
        identifying = false
        identificationRevision = scanRevision
    }

    func canSuggest(for eligible: [AIToolProvider]) -> Bool {
        identificationRevision == revision || AIToolDiscovery.directSetup(in: tools.filter { eligible.contains($0.id) }) != nil
    }

    func suggest(using discovery: AIToolSettingsDiscovery, eligible: [AIToolProvider]) async {
        guard !Task.isCancelled, eligible != recommendedFor else { return }
        recommendationRequest += 1
        let request = recommendationRequest
        recommendedFor = nil
        suggested = nil
        let evidence = tools.filter { $0.isDetected && eligible.contains($0.id) }
        guard !evidence.isEmpty else { return }
        if let direct = AIToolDiscovery.directSetup(in: evidence) {
            recommendedFor = eligible
            suggested = direct
            return
        }
        let pick = try? await discovery.recommend(evidence)
        guard !Task.isCancelled, request == recommendationRequest, let pick, evidence.contains(where: { $0.id == pick }) else { return }
        recommendedFor = eligible
        suggested = pick
    }
}

/// The URL can identify an alternate edition or a single app providing two tools.
private actor AIToolInstalledIcons {
    static let shared = AIToolInstalledIcons()
    private let cache = NSCache<NSURL, CGImage>()

    private init() { cache.countLimit = 12 }

    func image(for url: URL) -> CGImage? {
        guard !Task.isCancelled, url.isFileURL, url.pathExtension.lowercased() == "app" else { return nil }
        if let cached = cache.object(forKey: url as NSURL) { return cached }
        let metadata = try? url.resourceValues(forKeys: [.isDirectoryKey, .isReadableKey])
        guard metadata?.isDirectory == true, metadata?.isReadable == true else { return nil }

        let pixels = 64
        let bounds = CGRect(x: 0, y: 0, width: pixels, height: pixels)
        var proposed = bounds
        let icon = NSWorkspace.shared.icon(forFile: url.path(percentEncoded: false))
        guard let source = icon.cgImage(forProposedRect: &proposed, context: nil, hints: nil),
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                      bytesPerRow: pixels * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(source, in: bounds)
        guard let rendered = context.makeImage() else { return nil }
        cache.setObject(rendered, forKey: url as NSURL)
        return rendered
    }
}

@MainActor
struct AIToolProviderIcon: View {
    @Environment(\.daBinAccent) private var accent
    let provider: AIToolProvider
    let result: AIToolDiscoveryResult?
    @State private var installedIcon: CGImage?

    private var fallbackSymbol: String {
        switch provider {
        case .codex: "terminal.fill"
        case .claude: "asterisk"
        case .figma: "paintpalette.fill"
        case .chatgpt: "bubble.left.and.bubble.right.fill"
        case .cursor: "cursorarrow"
        case .windsurf: "wind"
        case .discovered: "app.badge"
        }
    }

    var body: some View {
        Group {
            if let installedIcon {
                Image(decorative: installedIcon, scale: 2).resizable().scaledToFit()
            } else if case .discovered = provider {
                Text(verbatim: String(provider.title.prefix(1))).daBinFont(17, weight: .semibold)
                    .frame(width: 30, height: 30)
                    .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
            } else {
                Image(systemName: fallbackSymbol).font(.system(size: 23)).foregroundStyle(Palette.muted)
            }
        }
        .frame(width: 32, height: 32)
        .accessibilityHidden(true)
        .task(id: result?.applicationURL) {
            installedIcon = nil
            guard let url = result?.applicationURL else { return }
            let icon = await AIToolInstalledIcons.shared.image(for: url)
            if !Task.isCancelled { installedIcon = icon }
        }
    }
}

@MainActor
struct AIToolProviderHeading: View {
    @Environment(\.daBinAccent) private var accent
    let provider: AIToolProvider
    let result: AIToolDiscoveryResult?
    let connectionStatus: String?
    let suggested: Bool
    let detail: String

    private var status: String? {
        if let connectionStatus { return connectionStatus }
        if result?.folderURL != nil { return "History folder found" }
        if result?.applicationURL != nil {
            if case .discovered = provider { return "Identified by Apple Intelligence" }
            return provider == .figma ? "Figma app found on this Mac" : "App found on this Mac"
        }
        return nil
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AIToolProviderIcon(provider: provider, result: result)
            VStack(alignment: .leading, spacing: 4) {
                Text(provider.title).daBinFont(16, weight: .semibold).accessibilityAddTraits(.isHeader)
                if let status {
                    Text(status).daBinFont(12, weight: .medium)
                        .foregroundStyle(Palette.foreground)
                        .accessibilityIdentifier("ai-tool-status-" + provider.rawValue)
                }
                if suggested, let result {
                    Label(result.setupAction.title, systemImage: "sparkles")
                        .daBinFont(12, weight: .medium).foregroundStyle(accent)
                        .accessibilityLabel("Suggested setup: " + result.setupAction.title)
                        .help("Suggested setup for a tool found on this Mac")
                        .accessibilityIdentifier("ai-tool-suggestion-" + provider.rawValue)
                }
                if connectionStatus == nil, let url = result?.folderURL {
                    let path = url.path(percentEncoded: false)
                    Label {
                        Text(verbatim: (path as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1).truncationMode(.middle)
                    } icon: { Image(systemName: "folder") }
                    .daBinFont(12).foregroundStyle(Palette.muted)
                    .help(path).accessibilityLabel("Suggested folder: " + path)
                    .accessibilityIdentifier("ai-tool-folder-" + provider.rawValue)
                }
                Text(detail).daBinFont(12).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
