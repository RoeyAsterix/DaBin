import AppKit
import Foundation
@testable import DaBinTestCore

@MainActor private struct ImageFlowReminders: ReminderNotificationClient {
    func authorization() async -> ReminderAuthorization { .denied }
    func requestAuthorization() async throws -> Bool { false }
    func pending() async -> [ScheduledReminder] { [] }
    func add(_ reminder: ScheduledReminder) async throws { }
    func removePending(_ identifiers: [String]) { }
    func removeDelivered(_ identifiers: [String]) { }
}
@main struct LocalImageFlowQA {
    @MainActor private static var checks = 0
    @MainActor private static func expect(_ value: @autoclosure () -> Bool, _ message: String = "Expectation failed") {
        checks += 1
        let passed = value(); print("CHECK \(checks): \(passed ? "passed" : "FAILED") \(message)"); fflush(stdout)
        if !passed { fatalError("LocalImageFlowQA check \(checks): \(message)") }
    }
    @MainActor static func main() async throws {
        expect(CommandLine.arguments.count == 3)
        let artifacts = URL(fileURLWithPath: CommandLine.arguments[1]), modelRoot = URL(fileURLWithPath: CommandLine.arguments[2])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DaBin-ImageFlow-"+UUID().uuidString)
        let suite = "DaBin.ImageFlow."+UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let store = try CaptureStore(root: root.appendingPathComponent("archive"), repairArchiveOnOpen: false)
        try store.workspace.createProject(name: "Studio", colorHex: "6D5387")
        let a = try await store.importData(Data(contentsOf: artifacts.appendingPathComponent("dog.jpg")), filename: "reference-A.jpg", at: Date().addingTimeInterval(-86_400), projectName: "Studio")
        let b = try await store.importData(Data(contentsOf: artifacts.appendingPathComponent("cats.jpg")), filename: "reference-B.jpg")
        a.title = "Reference A"; b.title = "Reference B"; try store.save(captures: [a,b])
        let indexURL = root.appendingPathComponent("index/vectors.sqlite")
        let service = LocalImageSearchController(storeRoot: store.root, defaults: defaults, modelRoot: modelRoot, cacheURL: indexURL)
        await service.check(); expect(service.ready)
        service.setEnabled(true)
        let previews = PreviewService(store: store, defaults: defaults)
        let automatic = AutoCaptureService(settings: AutoCaptureSettings(defaults: defaults), input: InputService(store: store),
            pasteboardProvider: { preconditionFailure("Image search QA must not access the clipboard") }, sourceApplicationProvider: { nil })
        let state = AppState(store: store, previews: previews, imageSearch: service,
            reminders: ReminderService(store: store, client: ImageFlowReminders()), autoCapture: automatic)
        defer { previews.shutdown(); automatic.shutdown(); state.focusSessions.shutdown(); state.shutdownNotificationPresentation() }
        state.searchEverything(); state.query = "dog"
        expect(state.searchGroups.isEmpty, "Neutral metadata must not supply a text match")
        let items = state.imageSearchItems; expect(items.count == 2)
        await service.search("dog", items: items)
        expect(service.error == nil && service.pending == 0 && service.failedImages == 0)
        expect(service.hits.count == 1 && service.hits[a.id] != nil)
        expect(state.searchGroups.flatMap(\.entries).map(\.id) == [a.id] && state.searchGroups[0].entries[0].isVisualMatch)
        state.query = "dog pdf"; expect(state.searchGroups.isEmpty, "Inferred filters must constrain visual matches too")
        state.query = "dog images"; expect(state.searchGroups.flatMap(\.entries).map(\.id) == [a.id])
        state.filter = .pdfs; expect(state.searchGroups.isEmpty)
        state.filter = .all;state.searchSource = "Missing source";expect(state.searchGroups.isEmpty)
        state.searchSource = nil;state.query = "cats";state.selectSearchProject("Studio")
        await service.search("cats",items: items);expect(state.searchGroups.isEmpty, "Project scopes must constrain visual matches")
        state.selectSearchProject(nil);expect(state.searchGroups.flatMap(\.entries).map(\.id) == [b.id])
        // Constructed vectors test ordering separately from the real-image
        // quality checks above. The older item must win by similarity.
        let probe = LocalImageModel(root: modelRoot)
        let queryVector = try await probe.textEmbedding("rankneedle")
        let length = sqrt(queryVector.reduce(Float(0)) { $0+$1*$1 })
        let unit = queryVector.map { $0/length }
        var axis = unit.map { -unit[0]*$0 }; axis[0] += 1
        let axisLength = sqrt(axis.reduce(Float(0)) { $0+$1*$1 }); axis = axis.map { $0/axisLength }
        let rankingIndex = LocalImageIndex(url: indexURL)
        for (capture, similarity) in [(a,Float(0.8)),(b,Float(0.4))] {
            let file = items.first { $0.id == capture.id }!.file
            let stamp = await CapturePreviewImageCache.shared.metadata(for: file)!.fileStamp
            let vector = zip(unit,axis).map { similarity*$0.0 + sqrt(1-similarity*similarity)*$0.1 }
            try await rankingIndex.insert(capture.id, stamp: stamp, vector: vector)
        }
        state.query = "rankneedle";await service.search("rankneedle",items: items)
        expect(service.hits.count == 2 && state.rankedSearchItems.compactMap { $0.captureEntry?.id } == [a.id,b.id])
        expect(state.searchDateGroups.first?.captureEntries.first?.id == b.id, "Date mode retains chronological days independently of relevance")
        await service.rebuildIndex();state.query = "cats";await service.search("cats",items: items)
        let older = Task { await service.search("dog",items: items) }
        await Task.yield()
        let newer = Task { await service.search("cats",items: items) }
        await older.value;await newer.value
        expect(service.matchedQuery == "cats" && service.hits[b.id] != nil && service.pending == 0)
        let alreadyCancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await service.search("dog", items: items)
        }
        await alreadyCancelled.value
        expect(service.matchedQuery == "cats" && service.hits[b.id] != nil && service.pending == 0,
               "An already cancelled search must preserve the active query and its results")
        let pending = Task { await service.search("dog",items: items) };await Task.yield()
        service.setEnabled(false);pending.cancel();await pending.value
        expect(service.hits.isEmpty && service.pending == 0 && state.searchGroups.isEmpty && state.imageSearchItems.isEmpty)
        service.setEnabled(true);state.query = "cats";await service.search("cats",items: items)
        let file = items.first { $0.id == b.id }!.file
        let stamp = await CapturePreviewImageCache.shared.metadata(for: file)!.fileStamp
        try store.moveToTrash(b)
        expect(state.searchGroups.isEmpty && !state.imageSearchItems.contains { $0.id == b.id })
        let inspection = LocalImageIndex(url: indexURL)
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        var retained = true
        while retained && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100));retained = try await inspection.contains(b.id,stamp: stamp)
        }
        expect(!retained, "Library deletion must prune cached vectors")
        await service.rebuildIndex();state.query = "dog";await service.search("dog",items: state.imageSearchItems)
        expect(service.error == nil && service.hits[a.id] != nil && service.requestRevision > 0)
        let receipt: [String: Any] = ["passed":true,"scope":"Actual local model and saved copies of two public documentation images with neutral metadata; AppState visual fusion, inferred/explicit/project/source filters, stale-query cancellation, disable, deletion pruning and rebuilding without a model download","modelRevision":LocalImageModel.revision,"rankingProbe":"Constructed normalized vectors separately verify similarity ordering against recency; real-image retrieval is verified before and after rebuilding.","userCapturesRead":false,"modelDownloadRequested":false]
        let data = try JSONSerialization.data(withJSONObject: receipt,options:[.prettyPrinted,.sortedKeys])
        try data.write(to: artifacts.appendingPathComponent("native-flow-verification.json"));print(String(decoding:data,as:UTF8.self))
    }
}
