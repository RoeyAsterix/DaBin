import AppKit
import Foundation
import Security
#if canImport(FoundationModels)
import FoundationModels
#endif

enum AIToolProvider: Hashable, Identifiable, Sendable {
    case codex, claude, figma, chatgpt, cursor, windsurf
    case discovered(bundleIdentifier: String, name: String)

    static let allCases: [Self] = [.codex, .claude, .figma, .chatgpt, .cursor, .windsurf]
    var id: Self { self }

    var rawValue: String {
        switch self {
        case .codex: "codex"
        case .claude: "claude"
        case .figma: "figma"
        case .chatgpt: "chatgpt"
        case .cursor: "cursor"
        case .windsurf: "windsurf"
        case .discovered(let identifier, _): "app:" + identifier.lowercased()
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.rawValue == rhs.rawValue }
    func hash(into hasher: inout Hasher) { hasher.combine(rawValue) }

    var supportsExportFolder: Bool {
        switch self {
        case .chatgpt, .cursor, .windsurf, .discovered: true
        case .codex, .claude, .figma: false
        }
    }

    static func discoveredApp(bundleIdentifier id: String, name: String) -> Self? {
        guard isImportableIdentifier(id) else { return nil }
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, label.count <= 72 else { return nil }
        for scalar in label.unicodeScalars where !displayNameCharacters.contains(scalar) { return nil }
        return .discovered(bundleIdentifier: id, name: label)
    }

    private static let displayNameCharacters = CharacterSet.alphanumerics.union(.nonBaseCharacters)
        .union(CharacterSet(charactersIn: " -_+.()&’'"))

    private static func isImportableIdentifier(_ id: String) -> Bool {
        guard id.utf8.count <= 160 else { return false }
        var hasSeparator = false
        var componentHasCharacters = false
        for byte in id.utf8 {
            switch byte {
            case 65...90, 97...122, 48...57, 45: // ASCII letters, digits, hyphen
                componentHasCharacters = true
            case 46: // '.' separates nonempty bundle-ID components.
                guard componentHasCharacters else { return false }
                hasSeparator = true
                componentHasCharacters = false
            default: return false
            }
        }
        guard hasSeparator, componentHasCharacters else { return false }
        let key = id.lowercased()
        guard !key.hasPrefix("com.apple."), !key.hasPrefix("com.dabin."), key != "com.exafunction.windsurfnext" else { return false }
        for provider in allCases where provider.bundleIdentifier.lowercased() == key { return false }
        return true
    }

    var title: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude"
        case .figma: "Figma Make"
        case .chatgpt: "ChatGPT"
        case .cursor: "Cursor"
        case .windsurf: "Windsurf / Devin Desktop"
        case .discovered(_, let name): name
        }
    }

    var bundleIdentifier: String {
        switch self {
        case .codex: "com.openai.codex"
        case .claude: "com.anthropic.claudefordesktop"
        case .figma: "com.figma.Desktop"
        case .chatgpt: "com.openai.chat"
        case .cursor: "com.todesktop.230313mzl4w4u92"
        case .windsurf: "com.exafunction.windsurf"
        case .discovered(let identifier, _): identifier
        }
    }
}

enum AIToolSetupAction: String, Sendable {
    case connectCodexHistory, chooseCodexHistory, chooseClaudeExport, addFigmaLink
    case chooseChatGPTFolder, chooseCursorFolder, chooseWindsurfFolder, chooseExportFolder

    var title: String {
        switch self {
        case .connectCodexHistory: "Connect the detected history folder"
        case .chooseCodexHistory: "Choose a Codex history folder"
        case .chooseClaudeExport: "Choose a Claude chat export"
        case .addFigmaLink: "Add a Figma Make link"
        case .chooseChatGPTFolder: "Choose a ChatGPT export folder"
        case .chooseCursorFolder: "Choose a Cursor export folder"
        case .chooseWindsurfFolder: "Choose a Windsurf or Devin export folder"
        case .chooseExportFolder: "Choose an export folder"
        }
    }
}

struct AIToolDiscoveryResult: Identifiable, Equatable, Sendable {
    let id: AIToolProvider
    let applicationURL: URL?
    let folderURL: URL?
    var isDetected: Bool { applicationURL != nil || folderURL != nil }

    var setupAction: AIToolSetupAction {
        switch id {
        case .codex: folderURL == nil ? .chooseCodexHistory : .connectCodexHistory
        case .claude: .chooseClaudeExport
        case .figma: .addFigmaLink
        case .chatgpt: .chooseChatGPTFolder
        case .cursor: .chooseCursorFolder
        case .windsurf: .chooseWindsurfFolder
        case .discovered: .chooseExportFolder
        }
    }
}

/// A lookup is evidence for displaying a suggestion. Only the existing, user-initiated
/// importer can obtain read access, choose exchanges, or create a connection.
enum AIToolDiscovery {
    static func scan() async throws -> [AIToolDiscoveryResult] {
        try Task.checkCancellation()
        let appDirectories = FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
        return try scan(application: { id in
            checkedApplication(identifier: id, registered: NSWorkspace.shared.urlForApplication(withBundleIdentifier: id),
                               appDirectories: appDirectories)
        }, codexCandidate: { CodexSessionFolder.defaultLocation() })
    }

    /// Launch Services can return no result for a newly installed app. Try only known
    /// product names in the Applications directories and verify the actual bundle ID.
    static func checkedApplication(identifier: String, registered: URL?, appDirectories: [URL]) -> URL? {
        let names: [String]
        switch identifier {
        case AIToolProvider.codex.bundleIdentifier: names = ["Codex.app", "ChatGPT.app"]
        case AIToolProvider.claude.bundleIdentifier: names = ["Claude.app"]
        case AIToolProvider.figma.bundleIdentifier: names = ["Figma.app"]
        case AIToolProvider.chatgpt.bundleIdentifier: names = ["ChatGPT.app", "ChatGPT Classic.app"]
        case AIToolProvider.cursor.bundleIdentifier: names = ["Cursor.app"]
        case AIToolProvider.windsurf.bundleIdentifier: names = ["Devin.app", "Windsurf.app"]
        case "com.exafunction.windsurfNext": names = ["Devin - Next.app", "Windsurf - Next.app"]
        default: return nil
        }
        func matches(_ url: URL) -> Bool {
            url.isFileURL && url.pathExtension.lowercased() == "app" && Bundle(url: url)?.bundleIdentifier == identifier
        }
        if let registered, matches(registered) { return registered }
        for directory in appDirectories {
            for name in names {
                let possible = directory.appendingPathComponent(name, isDirectory: true)
                if matches(possible) { return possible }
            }
        }
        return nil
    }

    /// All probes are bounded. Manual importers accept user-supplied exports
    /// or links; their private application data directories are never import sources.
    static func scan(application: (String) -> URL?, codexCandidate: () -> URL?,
                     unifiedChatGPT: (URL) -> Bool = isUnifiedChatGPT) throws -> [AIToolDiscoveryResult] {
        var apps: [AIToolProvider: URL] = [:]
        for provider in AIToolProvider.allCases {
            try Task.checkCancellation()
            apps[provider] = application(provider.bundleIdentifier)
        }
        if apps[.windsurf] == nil { apps[.windsurf] = application("com.exafunction.windsurfNext") }
        if apps[.chatgpt] == nil, let codex = apps[.codex], unifiedChatGPT(codex) {
            apps[.chatgpt] = codex
        }
        return try AIToolProvider.allCases.map { provider in
            try Task.checkCancellation()
            var folder: URL?
            if provider == .codex, let candidate = codexCandidate(), candidate.isFileURL {
                var isDirectory: ObjCBool = false
                if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory), isDirectory.boolValue {
                    folder = candidate
                }
            }
            return AIToolDiscoveryResult(id: provider, applicationURL: apps[provider], folderURL: folder)
        }
    }

    /// Some signed ChatGPT releases use the Codex bundle ID. A renamed Codex app or an
    /// unrelated same-named bundle does not qualify as evidence for two different tools.
    private static func isUnifiedChatGPT(_ url: URL) -> Bool {
        guard let bundle = Bundle(url: url), bundle.bundleIdentifier == AIToolProvider.codex.bundleIdentifier,
              bundle.object(forInfoDictionaryKey: "CFBundleName") as? String == "ChatGPT" else { return false }
        let requirement = #"anchor apple generic and identifier "com.openai.codex" and certificate leaf[subject.OU] = "2DC432GLL2""#
        var code: SecStaticCode?
        var identity: SecRequirement?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &identity) == errSecSuccess, let identity
        else { return false }
        // Verify bundle identity without hashing the entire application on a Settings visit.
        let flags = SecCSFlags(rawValue: kSecCSDoNotValidateResources | kSecCSDoNotValidateExecutable)
        return SecStaticCodeCheckValidity(code, flags, identity) == errSecSuccess
    }

    /// The on-device model gets only this vocabulary, never filesystem or chat strings.
    struct Evidence: Hashable, Sendable {
        let provider: AIToolProvider
        let installed: Bool
        let action: AIToolSetupAction

        var description: String {
            "\(provider.title) | app registered: \(installed) | setup: \(action.rawValue)"
        }
    }

    static func recommendedProvider(in results: [AIToolDiscoveryResult]) async throws -> AIToolProvider? {
        try await recommendedProvider(in: results, modelAvailable: { LocalAssistanceService.unavailableReason == nil },
                                      choose: { try await recommendations.choose(from: $0) })
    }

    private static func knownEvidence(in results: [AIToolDiscoveryResult]) -> [Evidence] {
        results.filter { $0.isDetected && AIToolProvider.allCases.contains($0.id) }.map {
            Evidence(provider: $0.id, installed: $0.applicationURL != nil, action: $0.setupAction)
        }
    }

    /// A verified history folder or a single eligible tool already determines the next action.
    static func directSetup(in results: [AIToolDiscoveryResult]) -> AIToolProvider? {
        directSetup(from: knownEvidence(in: results))
    }

    private static func directSetup(from evidence: [Evidence]) -> AIToolProvider? {
        if evidence.contains(where: { $0.action == .connectCodexHistory }) { return .codex }
        return evidence.count == 1 ? evidence[0].provider : nil
    }

    static func recommendedProvider(in results: [AIToolDiscoveryResult], modelAvailable: @Sendable () -> Bool,
                                    choose: @Sendable ([Evidence]) async throws -> String?) async throws -> AIToolProvider? {
        try Task.checkCancellation()
        let evidence = knownEvidence(in: results)
        if let direct = directSetup(from: evidence) { return direct }
        guard !evidence.isEmpty, modelAvailable() else { return nil }
        do {
            let choice = try await choose(evidence)
            try Task.checkCancellation()
            return evidence.first { $0.action.rawValue == choice }?.provider
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Model pressure, unsupported language and transient failures leave every manual path usable.
            try Task.checkCancellation()
            return nil
        }
    }

    private static let recommendations = Recommendations()

    private actor Recommendations {
        // One small in-memory entry. Paths can change without changing the available actions.
        private var last: (evidence: [Evidence], action: String)?

        func choose(from evidence: [Evidence]) async throws -> String? {
            try await LocalAssistancePreference.withPermission {
                try await self.choosePermitted(from: evidence)
            }
        }

        private func choosePermitted(from evidence: [Evidence]) async throws -> String? {
            try Task.checkCancellation()
            if let last, last.evidence == evidence { return last.action }
            #if canImport(FoundationModels)
            if #available(macOS 26, *) {
                let action = DynamicGenerationSchema(name: "SetupAction", anyOf: evidence.map { $0.action.rawValue })
                let decision = DynamicGenerationSchema(name: "SetupRecommendation", properties: [
                    .init(name: "action", schema: action)
                ])
                let schema = try GenerationSchema(root: decision, dependencies: [])
                let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: """
                    Help a DaBin user choose a local AI tool to set up. Pick exactly one offered setup action.
                    Choose a supported first step for a registered app. The user will choose their own
                    Claude export, Figma Make link, history or export folder when they connect.
                    """)
                let reply = try await session.respond(to: evidence.map(\.description).joined(separator: "\n"),
                                                      schema: schema, options: GenerationOptions(temperature: 0, maximumResponseTokens: 80))
                try Task.checkCancellation()
                struct Decision: Decodable { let action: String }
                let selected = try JSONDecoder().decode(Decision.self, from: Data(reply.content.jsonString.utf8)).action
                if evidence.contains(where: { $0.action.rawValue == selected }) { last = (evidence, selected) }
                return selected
            }
            #endif
            return nil
        }
    }
}
