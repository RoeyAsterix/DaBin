import Combine
import CryptoKit
import Foundation

struct LocalImageSearchItem: Sendable {
    let id: UUID
    let file: CapturePreviewFileReference
}

/// Optional, session-owned image search. The app stays idle until the user turns
/// it on. Indexing runs only while Search is open, one saved image at a time.
@MainActor final class LocalImageSearchController: ObservableObject {
    static let enabledKey = "DaBin.localImageSearch.v1"
    @Published private(set) var enabled: Bool
    @Published private(set) var ready = false
    @Published private(set) var downloading = false
    @Published private(set) var downloadedBytes = 0
    @Published private(set) var pending = 0
    @Published private(set) var failedImages = 0
    @Published private(set) var paused = false
    @Published private(set) var error: String?
    @Published private(set) var matchedQuery = ""
    @Published private(set) var hits: [UUID: Float] = [:]
    @Published private(set) var revision: UInt = 0
    @Published private(set) var requestRevision: UInt = 0
    private let defaults: UserDefaults
    private let model: LocalImageModel
    private let index: LocalImageIndex
    private var installation: Task<Void, Never>?
    private var idle: Task<Void, Never>?
    private var cleanup: Task<Void, Never>?
    private var generation: UInt = 0

    init(storeRoot: URL, defaults: UserDefaults, modelRoot: URL? = nil, cacheURL: URL? = nil) {
        self.defaults = defaults; enabled = defaults.bool(forKey: Self.enabledKey)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let name = SHA256.hash(data: Data(storeRoot.path.utf8)).map { String(format: "%02x", $0) }.joined()
        model = LocalImageModel(root: modelRoot ?? support.appendingPathComponent("DaBin/Models/"+LocalImageModel.revision))
        index = LocalImageIndex(url: cacheURL ?? cache.appendingPathComponent("DaBin/VisualSearch/"+name+"/"+LocalImageModel.revision+".sqlite"))
    }
    deinit { installation?.cancel(); idle?.cancel(); cleanup?.cancel() }
    func reconcile(eligible: @escaping @MainActor () -> Set<UUID>) {
        cleanup?.cancel()
        cleanup = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(600))
                guard let self else { return }
                let ids = eligible()
                try await index.prune(keeping: ids)
                let kept = hits.filter { ids.contains($0.key) }
                if kept.count != hits.count { hits = kept; revision &+= 1 }
            } catch { /* The rebuildable cache is retried on the next Search refresh. */ }
        }
    }
    func check() async { ready = await model.available() }
    func setup() {
        guard !downloading else { return }
        error = nil; downloading = true; downloadedBytes = 0
        installation = Task { [weak self] in
            guard let self else { return }
            defer { downloading = false; installation = nil }
            do {
                try await model.install { [weak self] count in await self?.downloadProgress(count) }
                try Task.checkCancellation(); ready = true; setEnabled(true)
            } catch is CancellationError { }
            catch {
                // URLSession can report URLError.cancelled rather than
                // CancellationError when the user cancels a download.
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
    private func downloadProgress(_ bytes: Int) { downloadedBytes = bytes }
    func cancelDownload() { installation?.cancel() }
    func setEnabled(_ value: Bool) {
        enabled = value; defaults.set(value, forKey: Self.enabledKey)
        generation &+= 1; hits = [:]; matchedQuery = ""; pending = 0; paused = false; failedImages = 0
        revision &+= 1
        if !value { Task { await model.unload() } }
    }
    func retry() { requestRevision &+= 1 }
    func rebuildIndex() async {
        generation &+= 1; pending = 0; hits = [:]; matchedQuery = ""
        do { try await index.remove(); error = nil; revision &+= 1; retry() }
        catch { self.error = error.localizedDescription }
    }
    func removeModel() async {
        installation?.cancel(); await installation?.value
        setEnabled(false)
        do { try await model.remove(); try await index.remove(); ready = false; error = nil }
        catch { self.error = error.localizedDescription }
    }
    func search(_ query: String, items: [LocalImageSearchItem]) async {
        // A cancelled view task must not clear a newer query's results.
        guard !Task.isCancelled else { return }
        generation &+= 1; let request = generation
        idle?.cancel(); hits = [:]; matchedQuery = ""; failedImages = 0; pending = 0; paused = false
        await check()
        guard generation == request, !Task.isCancelled, enabled, ready,
              !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        pending = items.count
        defer {
            if generation == request {
                pending = 0
                idle = Task { [model] in
                    do { try await Task.sleep(for: .seconds(30)); await model.unload() } catch { }
                }
            }
        }
        do {
            try await Task.sleep(for: .milliseconds(180))
            guard generation == request else { return }
            let embedding = try await model.textEmbedding(query)
            let eligible = Set(items.map(\.id))
            func publish() async throws {
                let matches = try await index.matches(embedding, eligible: eligible)
                guard generation == request, !Task.isCancelled else { return }
                hits = matches; matchedQuery = query; revision &+= 1
            }
            try await publish()
            guard generation == request, !Task.isCancelled, enabled else { return }
            pending = items.count
            for item in items {
                try Task.checkCancellation(); guard generation == request, enabled else { return }
                if ProcessInfo.processInfo.isLowPowerModeEnabled || ProcessInfo.processInfo.thermalState == .serious || ProcessInfo.processInfo.thermalState == .critical {
                    paused = true; break
                }
                let url = await CapturePreviewImageCache.shared.resolvedURL(for: item.file)
                let stamp = await CapturePreviewImageCache.shared.metadata(for: item.file)?.fileStamp
                try Task.checkCancellation(); guard generation == request, enabled else { return }
                if let url, let stamp {
                    let cached = try await index.contains(item.id, stamp: stamp)
                    try Task.checkCancellation(); guard generation == request, enabled else { return }
                    if !cached {
                        do {
                            let vector = try await model.imageEmbedding(url)
                            try Task.checkCancellation(); guard generation == request, enabled else { return }
                            let currentStamp = await CapturePreviewImageCache.shared.metadata(for: item.file)?.fileStamp
                            try Task.checkCancellation(); guard generation == request, enabled else { return }
                            if currentStamp == stamp { try await index.insert(item.id, stamp: stamp, vector: vector) }
                            else { failedImages += 1 }
                        } catch is CancellationError { throw CancellationError() }
                        catch { if generation == request { failedImages += 1 } }
                    }
                } else { failedImages += 1 }
                try Task.checkCancellation(); guard generation == request, enabled else { return }
                pending -= 1
                if pending % 20 == 0 { try await publish() }
                // Yield between images rather than monopolizing CPU during an import.
                try await Task.sleep(for: .milliseconds(35))
            }
            try Task.checkCancellation(); guard generation == request else { return }
            try await index.prune(keeping: eligible)
            try await publish(); error = nil
        } catch is CancellationError { }
        catch { if generation == request { self.error = error.localizedDescription } }
    }
}
