import Combine
import Foundation

/// Read-only, in-memory index for the already authorized Codex history folder.
/// A separate bounded header cache preserves the full importer's cache.
@MainActor final class CodexRecentChatIndex: ObservableObject {
    @Published private(set) var catalog: CodexProjectCatalog?
    private let interval: Duration
    private var headers = CodexCatalogHeaders()
    private var worker: Task<Void, Never>?
    private var lastStarted: ContinuousClock.Instant?
    private var pending = false
    private var generation = 0

    init(interval: Duration = .seconds(15)) { self.interval = interval }

    func refresh(folder: URL, stillAuthorized: @escaping @MainActor () -> Bool) {
        if worker != nil { pending = true; return }
        let token = generation
        let headers = headers
        let delay = lastStarted.map { max(.zero, interval - $0.duration(to: .now)) } ?? .zero
        worker = Task(priority: .utility) { [weak self] in
            if delay > .zero {
                do { try await Task.sleep(for: delay) } catch { return }
            }
            guard let self, self.generation == token, !Task.isCancelled else { return }
            self.pending = false
            guard stillAuthorized() else { self.reset(); return }
            self.lastStarted = .now
            let granted = folder.startAccessingSecurityScopedResource()
            let result = try? await CodexProjectCatalog.recent(in: folder, headers: headers)
            if granted { folder.stopAccessingSecurityScopedResource() }
            guard self.generation == token, !Task.isCancelled else { return }
            guard stillAuthorized() else { self.reset(); return }
            self.catalog = result
            self.worker = nil
            if self.pending { self.refresh(folder: folder, stillAuthorized: stillAuthorized) }
        }
    }

    func reset() {
        generation &+= 1
        worker?.cancel()
        worker = nil
        lastStarted = nil
        pending = false
        catalog = nil
        headers = CodexCatalogHeaders()
    }

    deinit { worker?.cancel() }
}
