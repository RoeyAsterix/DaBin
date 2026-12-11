import Foundation
import Darwin
@testable import DaBinTestCore

@main struct LocalImageInstallerQA {
    @MainActor static func main() async {
        let output = URL(fileURLWithPath: CommandLine.arguments[1])
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("DaBin-ImageInstaller-"+UUID().uuidString)
        let modelRoot = parent.appendingPathComponent("model")
        let suite = "DaBin.ImageInstaller."+UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        var checks: [[String: Any]] = []
        func check(_ passed: Bool, _ message: String) {
            checks.append(["passed": passed,"message":message]);print("\(passed ? "PASS" : "FAIL"): \(message)");fflush(stdout)
        }
        var exitCode: Int32 = 1
        do {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true, attributes:[.posixPermissions:0o700])
            let service = LocalImageSearchController(storeRoot:parent.appendingPathComponent("archive"),defaults:defaults,modelRoot:modelRoot,cacheURL:parent.appendingPathComponent("vectors.sqlite"))
            await service.check();check(!service.enabled && !service.ready,"Optional search starts disabled with no model")
            service.setup()
            var deadline = ContinuousClock.now.advanced(by:.seconds(60))
            while service.downloading && service.downloadedBytes == 0 && ContinuousClock.now < deadline { try await Task.sleep(for:.milliseconds(5)) }
            check(service.downloading && service.downloadedBytes > 0,"The actual fixed-URL download reports progress")
            service.cancelDownload()
            deadline = ContinuousClock.now.advanced(by:.seconds(30))
            while service.downloading && ContinuousClock.now < deadline { try await Task.sleep(for:.milliseconds(5)) }
            check(!service.downloading && !service.enabled && !service.ready,"Cancel settles without enabling an incomplete model")
            let cancelError = service.error
            check(cancelError == nil,"User cancellation does not show a download error: \(cancelError ?? "none")")
            check(!FileManager.default.fileExists(atPath:modelRoot.path),"Cancel does not publish a partial model")
            check(try FileManager.default.contentsOfDirectory(atPath:parent.path).allSatisfy { !$0.hasPrefix("download-") },"Cancel removes its private download staging")
            service.setup()
            deadline = ContinuousClock.now.advanced(by:.seconds(300))
            while service.downloading && ContinuousClock.now < deadline { try await Task.sleep(for:.milliseconds(50)) }
            check(!service.downloading && service.ready && service.enabled && service.error == nil,"Retry downloads, verifies, compiles and enables the exact model: \(service.error ?? "none")")
            check(service.downloadedBytes == LocalImageModel.downloadBytes,"Every required runtime byte was received")
            if service.ready {
                let model = LocalImageModel(root:modelRoot)
                let vector = try await model.textEmbedding("a red flower")
                check(vector.count == 512 && vector.allSatisfy(\.isFinite),"The installed model performs actual local inference")
                await model.unload()
                await service.removeModel()
                check(!service.ready && !service.enabled && service.error == nil && !FileManager.default.fileExists(atPath:modelRoot.path),"Remove deletes the model and disables search")
            }
            let passed = checks.allSatisfy { ($0["passed"] as? Bool) == true }
            let receipt:[String:Any] = ["passed":passed,"checks":checks,"modelRevision":LocalImageModel.revision,"downloadBytes":LocalImageModel.downloadBytes,"cancelError":cancelError as Any? ?? NSNull(),"scope":"Actual production controller setup/cancel/retry/remove, anonymous pinned GitHub URLs, production asset validation and CoreML compilation/inference in an isolated fixture. No user captures, queries or model preferences accessed."]
            try JSONSerialization.data(withJSONObject:receipt,options:[.prettyPrinted,.sortedKeys]).write(to:output)
            exitCode = passed ? 0 : 1
        } catch {
            let receipt:[String:Any] = ["passed":false,"checks":checks,"error":error.localizedDescription]
            try? JSONSerialization.data(withJSONObject:receipt,options:[.prettyPrinted,.sortedKeys]).write(to:output)
            print("FAILED: \(error)")
        }
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: parent)
        exit(exitCode)
    }
}
