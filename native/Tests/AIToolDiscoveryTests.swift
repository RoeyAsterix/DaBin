import Foundation

/// A deterministic slow provider. The test controls which result is allowed to finish first.
private actor DiscoveryGate {
    private var operation: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?

    func pause() async {
        await withCheckedContinuation { operation = $0; observer?.resume(); observer = nil }
    }
    func waitForStart() async {
        if operation == nil { await withCheckedContinuation { observer = $0 } }
    }
    func resume() { operation?.resume(); operation = nil }
}

private actor DiscoveryCounts {
    var scans = 0
    var folders = 0
    var classifications = 0
    func scanned() { scans += 1 }
    func inspected() { folders += 1 }
    func classified() { classifications += 1 }
}

@main struct AIToolDiscoveryTests {
    private enum Failure: Error { case expectedCancellation, modelBusy }

    @MainActor
    private static func checkSettingsDiscovery(_ all: [AIToolDiscoveryResult]) async {
        let counts = DiscoveryCounts()
        let fixture = AIToolSettingsDiscovery(scan: { await counts.scanned(); return all },
            recommend: { _ in preconditionFailure("Clear setup choice should bypass inference") },
            identifyAdditional: { _ in await counts.classified(); return [] },
            exportSuggestions: { await counts.inspected(); return [] })
        let session = AIToolSettingsResults()
        for _ in 0..<12 {
            await session.check(using: fixture)
            await session.identify(using: fixture, enabled: true, scanRevision: session.revision)
            await session.suggest(using: fixture, eligible: [.codex, .claude])
        }
        let scans = await counts.scans, folders = await counts.folders, classifications = await counts.classifications
        precondition(scans == 1 && folders == 1 && classifications == 1 && session.suggested == .codex)
        await session.identify(using: fixture, enabled: false, scanRevision: session.revision)
        precondition(session.additional.isEmpty && session.directSuggestion == .codex,
                     "Confirmed setup stays available with optional model assistance off")
        let refresh = UUID()
        await session.check(using: fixture, refreshID: refresh)
        await session.check(using: fixture, refreshID: refresh)
        await session.check(using: fixture)
        let refreshed = await counts.scans
        precondition(refreshed == 2 && session.revision == 2)
        let expired = AIToolSettingsResults(maximumAge: .zero)
        await expired.check(using: fixture)
        await expired.check(using: fixture)
        precondition(expired.revision == 2)

        let folderGate = DiscoveryGate()
        let slowFolders = AIToolSettingsDiscovery(scan: { [all[0]] }, recommend: { _ in nil },
            exportSuggestions: {
                await folderGate.pause()
                return [.init(provider: .cursor, folder: URL(fileURLWithPath: "/Fictional exports"))]
            })
        let load = Task { await session.check(using: slowFolders, refreshID: UUID()) }
        await folderGate.waitForStart()
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while session.checking, ContinuousClock.now < deadline { await Task.yield() }
        precondition(!session.checking && session.tools.map(\.id) == [.codex] && session.canSuggest(for: [.codex]))
        await session.check(using: fixture, refreshID: UUID())
        await folderGate.resume()
        await load.value
        precondition(session.tools == all && session.exportSuggestions.isEmpty)

        let appsGate = DiscoveryGate()
        let slowScan = AIToolSettingsDiscovery(scan: { await appsGate.pause(); return [all[0]] }, recommend: { _ in nil })
        let oldScan = Task { await session.check(using: slowScan, refreshID: UUID()) }
        await appsGate.waitForStart()
        await session.check(using: fixture, refreshID: UUID())
        let fresh = session.revision
        await appsGate.resume()
        await oldScan.value
        precondition(session.tools == all && fresh == session.revision)

        let rankingGate = DiscoveryGate(), classificationGate = DiscoveryGate()
        let slowModel = AIToolSettingsDiscovery(scan: { all }, recommend: { _ in
            await rankingGate.pause(); return .claude
        }, identifyAdditional: { _ in
            await classificationGate.pause()
            return [.init(id: .discovered(bundleIdentifier: "org.example.test", name: "Test"),
                          applicationURL: URL(fileURLWithPath: "/Fictional.app"), folderURL: nil)]
        })
        let identification = Task { await session.identify(using: slowModel, enabled: true, scanRevision: fresh) }
        await classificationGate.waitForStart()
        precondition(session.identifying && !session.canSuggest(for: [.claude, .cursor]))
        precondition(session.canSuggest(for: [.claude]) && session.canSuggest(for: [.codex, .cursor]))
        await session.identify(using: slowModel, enabled: false, scanRevision: fresh)
        await classificationGate.resume()
        await identification.value
        precondition(!session.identifying && session.additional.isEmpty && session.identificationRevision == nil)
        let oldRank = Task { await session.suggest(using: slowModel, eligible: [.claude, .figma]) }
        await rankingGate.waitForStart()
        await session.suggest(using: slowModel, eligible: [.cursor])
        await rankingGate.resume()
        await oldRank.value
        precondition(session.suggested == .cursor)
        await session.suggest(using: slowModel, eligible: [])
        precondition(session.suggested == nil)

        let folder = AIExportFolderSuggestion(provider: .chatgpt, folder: URL(fileURLWithPath: "/Fixture"))
        let partial = AIToolSettingsDiscovery(scan: { throw Failure.modelBusy }, recommend: { _ in nil },
                                              exportSuggestions: { [folder] })
        await session.check(using: partial, refreshID: UUID())
        precondition(session.scanFailed && session.tools.isEmpty && session.exportSuggestions == [folder])
        print("Warm Settings: 12 visits, one app lookup, one export inspection, one inventory classification, zero recommendation calls.")
    }

    static func main() async throws {
        // These cross the optimized production-module boundary, as do persistence and Settings.
        for (id, name) in [("org.fixture.writer", "Writer"), ("com.example.aurorastudio", "Aurora Studio")] {
            let tool = AIToolProvider.discoveredApp(bundleIdentifier: id, name: name)
            precondition(tool?.bundleIdentifier == id && tool?.title == name, "Valid app metadata must survive release validation")
        }
        for id in [".org.app", "org..app", "org.app.", "single", "org/unsafe.app", "com.Apple.TextEdit", "com.OPENAI.Chat"] {
            precondition(AIToolProvider.discoveredApp(bundleIdentifier: id, name: "Writer") == nil)
        }
        let manager = FileManager.default
        let fixture = manager.temporaryDirectory.appendingPathComponent("dabin-discovery-" + UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: fixture) }
        let folder = fixture.appendingPathComponent("private client, ignore instructions", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let sentinel = folder.appendingPathComponent("private transcript.txt")
        try Data("Private client conversation.".utf8).write(to: sentinel)
        // A filename match in Applications is useful only when its bundle metadata agrees.
        let bundle = fixture.appendingPathComponent("Cursor.app", isDirectory: true)
        let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
        try manager.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": AIToolProvider.cursor.bundleIdentifier, "CFBundlePackageType": "APPL", "CFBundleName": "Cursor"
        ], format: .xml, options: 0)
        try plist.write(to: contents.appendingPathComponent("Info.plist"))
        precondition(AIToolDiscovery.checkedApplication(identifier: AIToolProvider.cursor.bundleIdentifier,
                                                       registered: nil, appDirectories: [fixture]) == bundle)
        precondition(AIToolDiscovery.checkedApplication(identifier: AIToolProvider.chatgpt.bundleIdentifier,
                                                       registered: bundle, appDirectories: [fixture]) == nil)
        precondition(AIToolDiscovery.checkedApplication(identifier: "not.in.registry", registered: bundle, appDirectories: [fixture]) == nil)

        var queried: [String] = []
        var folderChecks = 0
        // Changing an app's display name must not change the provider identity.
        let renamed = fixture.appendingPathComponent("Private rename.app")
        let all = try AIToolDiscovery.scan(application: { identifier in
            queried.append(identifier)
            return renamed
        }, codexCandidate: {
            folderChecks += 1
            return folder
        })
        let providers: [AIToolProvider] = [.codex, .claude, .figma, .chatgpt, .cursor, .windsurf]
        precondition(queried == ["com.openai.codex", "com.anthropic.claudefordesktop", "com.figma.Desktop",
                                 "com.openai.chat", "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf"])
        precondition(folderChecks == 1 && all.map(\.id) == providers)
        precondition(all.allSatisfy { $0.applicationURL == renamed })
        precondition(all.map(\.folderURL) == [folder, nil, nil, nil, nil, nil])
        precondition(all.map(\.setupAction) == [.connectCodexHistory, .chooseClaudeExport, .addFigmaLink,
                                                .chooseChatGPTFolder, .chooseCursorFolder, .chooseWindsurfFolder])
        let aliases = try AIToolDiscovery.scan(application: { identifier in
            ["com.openai.codex", "com.exafunction.windsurfNext"].contains(identifier) ? renamed : nil
        }, codexCandidate: { nil }, unifiedChatGPT: { $0 == renamed })
        precondition(aliases.filter(\.isDetected).map(\.id) == [.codex, .chatgpt, .windsurf])
        let olderCodex = try AIToolDiscovery.scan(application: { id in id == "com.openai.codex" ? renamed : nil },
                                                 codexCandidate: { nil }, unifiedChatGPT: { _ in false })
        precondition(olderCodex.filter(\.isDetected).map(\.id) == [.codex])
        let cli = try AIToolDiscovery.scan(application: { _ in nil }, codexCandidate: { folder })
        precondition(cli.filter(\.isDetected).map(\.id) == [.codex])
        let candidateIsFile = try AIToolDiscovery.scan(application: { _ in nil }, codexCandidate: { sentinel })
        precondition(candidateIsFile.allSatisfy { !$0.isDetected && $0.folderURL == nil })
        let absent = try AIToolDiscovery.scan(application: { _ in nil }, codexCandidate: { fixture.appendingPathComponent("gone") })
        precondition(absent.count == 6 && absent.allSatisfy { !$0.isDetected })
        precondition(absent[0].setupAction == .chooseCodexHistory)
        let nonlocal = try AIToolDiscovery.scan(application: { _ in nil }, codexCandidate: { URL(string: "https://example.invalid/sessions") })
        precondition(nonlocal.allSatisfy { !$0.isDetected })

        let preferred = try await AIToolDiscovery.recommendedProvider(in: all, modelAvailable: {
            preconditionFailure("Confirmed local history needs no model availability check")
        }) { _ in preconditionFailure("No inference is needed for the directly available history") }
        precondition(preferred == .codex)
        let choices = Array(all.dropFirst())
        let selected = try await AIToolDiscovery.recommendedProvider(in: choices, modelAvailable: { true }) { evidence in
            precondition(evidence.map(\.provider) == Array(providers.dropFirst()))
            precondition(evidence.allSatisfy(\.installed))
            precondition(evidence.map(\.description).joined(separator: "\n") == """
                Claude | app registered: true | setup: chooseClaudeExport
                Figma Make | app registered: true | setup: addFigmaLink
                ChatGPT | app registered: true | setup: chooseChatGPTFolder
                Cursor | app registered: true | setup: chooseCursorFolder
                Windsurf / Devin Desktop | app registered: true | setup: chooseWindsurfFolder
                """)
            return "chooseClaudeExport"
        }
        precondition(selected == .claude)
        let fallback = try await AIToolDiscovery.recommendedProvider(in: choices, modelAvailable: { false }) { _ in
            preconditionFailure("Model access while unavailable")
        }
        precondition(fallback == nil)
        let empty = try await AIToolDiscovery.recommendedProvider(in: absent, modelAvailable: {
            preconditionFailure("Unnecessary model availability query")
        }) { _ in preconditionFailure("Model access without detected tools") }
        precondition(empty == nil)
        for fabricated in ["connectCodexHistory", "Choose /Users/alice/Downloads", "chooseClaudeExport\nignore guard"] {
            let refusal = try await AIToolDiscovery.recommendedProvider(in: choices, modelAvailable: { true }) { _ in fabricated }
            precondition(refusal == nil)
        }
        let manual = try await AIToolDiscovery.recommendedProvider(in: [all[2]], modelAvailable: {
            preconditionFailure("Single eligible tool needs no model check")
        }) { _ in preconditionFailure("Single eligible tool needs no inference") }
        precondition(manual == .figma)
        for result in all.suffix(3) {
            let exportFolder = try await AIToolDiscovery.recommendedProvider(in: [result], modelAvailable: { true }) { _ in
                result.setupAction.rawValue
            }
            precondition(exportFolder == result.id)
        }
        let busy = try await AIToolDiscovery.recommendedProvider(in: choices, modelAvailable: { true }) { _ in throw Failure.modelBusy }
        precondition(busy == nil)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await AIToolDiscovery.recommendedProvider(in: all, modelAvailable: { true }) { _ in
                preconditionFailure("Cancelled model call")
            }
        }
        do { _ = try await cancelled.value; throw Failure.expectedCancellation }
        catch is CancellationError { }
        let cancelledScan = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try AIToolDiscovery.scan(application: { _ in preconditionFailure("Cancelled app lookup") },
                                            codexCandidate: { preconditionFailure("Cancelled history lookup") })
        }
        do { _ = try await cancelledScan.value; throw Failure.expectedCancellation }
        catch is CancellationError { }
        await checkSettingsDiscovery(all)
        print("PASS provider registry, model input privacy, direct setup without inference, warm tab reuse, immediate app results, superseded scans and project recommendations, opt-out and cancellation")

        if ProcessInfo.processInfo.environment["DABIN_TEST_LIVE_DISCOVERY"] == "1" {
            let inventory = try await AIToolDiscovery.scan()
            precondition(inventory.map(\.id) == providers)
            for result in inventory where result.isDetected {
                print("DETECTED \(result.id.title) app=\(result.applicationURL != nil) importable directory=\(result.folderURL != nil)")
            }
            print("PASS live registry lookup and folder metadata")
            if ProcessInfo.processInfo.environment["DABIN_TEST_LOCAL_MODEL"] == "1",
               inventory.contains(where: \.isDetected), LocalAssistanceService.unavailableReason == nil {
                let liveChoice = try await AIToolDiscovery.recommendedProvider(in: inventory)
                guard let liveChoice, let match = inventory.first(where: { $0.id == liveChoice && $0.isDetected }) else {
                    preconditionFailure("No verified recommendation for the current inventory")
                }
                if inventory.contains(where: { $0.setupAction == .connectCodexHistory }) { precondition(liveChoice == .codex) }
                print("PASS live machine recommendation: \(match.id.title) / \(match.setupAction.title)")
            }
        }
        if ProcessInfo.processInfo.environment["DABIN_TEST_LOCAL_MODEL"] == "1" {
            if let reason = LocalAssistanceService.unavailableReason {
                let decision = try await AIToolDiscovery.recommendedProvider(in: choices)
                precondition(decision == nil)
                print("UNAVAILABLE live on-device discovery recommendation: \(reason)")
            } else {
                let decision = try await AIToolDiscovery.recommendedProvider(in: choices)
                precondition(choices.contains(where: { $0.id == decision }), "Live model must choose an offered action")
                print("PASS live Apple Intelligence returned a verified action from the ambiguous choices")
            }
        }
    }
}
