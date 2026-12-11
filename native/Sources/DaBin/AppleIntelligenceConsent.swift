import Foundation

/// The historical key is retained so explicit on/off choices survive upgrades.
/// An unset or malformed value never authorizes model inference.
enum LocalAssistancePreference {
    static let enabledKey = "DaBin.LocalAssistance.enabled"
    static let disabledMessage = "Apple Intelligence is off in DaBin. Enable it in Settings → AI Tools to use this feature."
    private static let requests = ConsentRequests()

    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? false
    }

    /// Use this boundary for the Settings binding, including injected app storage.
    /// Revocation cancels active jobs and invalidates their results across off/on.
    static func updateConsent(_ update: () -> Void) {
        requests.invalidate()
        update()
        requests.invalidate()
    }

    static func withPermission<Value: Sendable>(
        preferences: Preferences = Preferences(.standard),
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        let revision = requests.revision()
        guard preferences.isEnabled else { throw LocalAssistanceError.unavailable(disabledMessage) }
        let task = Task {
            try check(revision, preferences: preferences)
            let value = try await operation()
            try Task.checkCancellation()
            try check(revision, preferences: preferences)
            return value
        }
        let id = UUID()
        guard requests.register(id, revision: revision, cancel: { task.cancel() }) else {
            task.cancel()
            throw CancellationError()
        }
        defer { requests.remove(id) }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private static func check(_ revision: UUID, preferences: Preferences) throws {
        try Task.checkCancellation()
        guard preferences.isEnabled, requests.isCurrent(revision) else { throw CancellationError() }
    }

    // UserDefaults supports concurrent access. The wrapper only carries that
    // reference across the request task; it exposes no unsynchronized state.
    final class Preferences: @unchecked Sendable {
        let defaults: UserDefaults
        init(_ defaults: UserDefaults) { self.defaults = defaults }
        var isEnabled: Bool { LocalAssistancePreference.isEnabled(in: defaults) }
    }

    private final class ConsentRequests: @unchecked Sendable {
        private let lock = NSLock()
        private var current = UUID()
        private var active: [UUID: @Sendable () -> Void] = [:]

        func revision() -> UUID { lock.withLock { current } }
        func isCurrent(_ revision: UUID) -> Bool { lock.withLock { current == revision } }
        func register(_ id: UUID, revision: UUID, cancel: @escaping @Sendable () -> Void) -> Bool {
            lock.withLock {
                guard current == revision else { return false }
                active[id] = cancel
                return true
            }
        }
        func remove(_ id: UUID) { lock.withLock { _ = active.removeValue(forKey: id) } }
        func invalidate() {
            let cancel = lock.withLock {
                current = UUID()
                let callbacks = Array(active.values)
                active.removeAll()
                return callbacks
            }
            cancel.forEach { $0() }
        }
    }
}
