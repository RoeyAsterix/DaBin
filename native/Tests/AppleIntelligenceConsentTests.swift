import Foundation

@main struct AppleIntelligenceConsentTests {
    actor Probe {
        var calls = 0
        var pending: CheckedContinuation<String, Never>?
        func run() async -> String {
            calls += 1
            return await withCheckedContinuation { pending = $0 }
        }
        func finish() { pending?.resume(returning: "Synthetic result"); pending = nil }
        var waiting: Bool { pending != nil }
    }

    @MainActor static func main() async throws {
        let name = "DaBin.AppleIntelligenceConsentTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        var checks = 0
        func expect(_ value: Bool, _ text: String) throws {
            checks += 1
            if !value { throw NSError(domain: "AppleIntelligenceConsentTests", code: checks,
                                     userInfo: [NSLocalizedDescriptionKey: text]) }
        }
        try expect(!LocalAssistancePreference.isEnabled(in: defaults), "Unspecified consent is off")
        try expect(defaults.persistentDomain(forName: name) == nil, "Reading consent does not write preferences")
        defaults.set("invalid", forKey: LocalAssistancePreference.enabledKey)
        try expect(!LocalAssistancePreference.isEnabled(in: defaults), "Malformed consent is off")
        let denied = Probe()
        do {
            _ = try await LocalAssistancePreference.withPermission(preferences: .init(defaults)) { await denied.run() }
            throw NSError(domain: "Expected denial", code: 1)
        } catch LocalAssistanceError.unavailable(let message) {
            try expect(message == LocalAssistancePreference.disabledMessage, "The disabled state explains where to opt in")
        }
        try expect(await denied.calls == 0, "No inference operation starts while off")
        LocalAssistancePreference.updateConsent { defaults.set(true, forKey: LocalAssistancePreference.enabledKey) }
        try expect(LocalAssistancePreference.isEnabled(in: defaults), "Explicit opt-in is enabled")
        try expect(LocalAssistancePreference.isEnabled(in: UserDefaults(suiteName: name)!), "Opt-in survives reopening preferences")
        let value = try await LocalAssistancePreference.withPermission(preferences: .init(defaults)) { "Allowed" }
        try expect(value == "Allowed", "An enabled operation can return its result")

        let late = Probe()
        let request = Task { try await LocalAssistancePreference.withPermission(preferences: .init(defaults)) { await late.run() } }
        while !(await late.waiting) { await Task.yield() }
        LocalAssistancePreference.updateConsent { defaults.set(false, forKey: LocalAssistancePreference.enabledKey) }
        LocalAssistancePreference.updateConsent { defaults.set(true, forKey: LocalAssistancePreference.enabledKey) }
        await late.finish()
        do { _ = try await request.value; throw NSError(domain: "Stale result accepted", code: 1) }
        catch is CancellationError { try expect(true, "Off/on cannot revive an in-flight result even if the provider ignores cancellation") }

        let canceled = Probe()
        let canceledTask = Task { try await LocalAssistancePreference.withPermission(preferences: .init(defaults)) { await canceled.run() } }
        while !(await canceled.waiting) { await Task.yield() }
        canceledTask.cancel()
        await canceled.finish()
        do { _ = try await canceledTask.value; throw NSError(domain: "Cancellation ignored", code: 1) }
        catch is CancellationError { try expect(true, "Caller cancellation propagates through the consent boundary") }
        LocalAssistancePreference.updateConsent { defaults.set(false, forKey: LocalAssistancePreference.enabledKey) }
        try expect(!LocalAssistancePreference.isEnabled(in: UserDefaults(suiteName: name)!), "Opt-out survives reopening preferences")
        try expect(defaults.persistentDomain(forName: name)?.count == 1, "Only consent is persisted, never model output")
        print("PASS: \(checks) optional Apple Intelligence consent, persistence, no-inference and cancellation checks")
    }
}
