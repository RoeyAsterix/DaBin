import CoreML
import CryptoKit
import Darwin
import Foundation

@main struct LocalImageModelQA {
    static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return status == KERN_SUCCESS ? info.phys_footprint : 0
    }
    static func residentBytes() -> UInt64 {
        var info = mach_task_basic_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) }
        }
        return status == KERN_SUCCESS ? info.resident_size : 0
    }
    static func main() async throws {
        let arguments = CommandLine.arguments
        guard arguments.count == 4 else { fatalError("Expected prepare|verify, artifact directory, and private model directory") }
        let artifacts = URL(fileURLWithPath: arguments[2]), root = URL(fileURLWithPath: arguments[3])
        if arguments[1] == "prepare" {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            for asset in LocalImageModel.assets {
                let path = asset.path == "tokenizer.json" ? artifacts.appendingPathComponent("tokenizer.json") : artifacts.appendingPathComponent("model-assets/"+asset.path)
                let data = try Data(contentsOf: path, options: .mappedIfSafe)
                precondition(data.count == asset.size && SHA256.hash(data: data).map { String(format: "%02x",$0) }.joined() == asset.sha256)
            }
            for name in ["image","text"] {
                let compiled = try await MLModel.compileModel(at: artifacts.appendingPathComponent("model-assets/"+name+".mlpackage"))
                let destination = root.appendingPathComponent(name+".mlmodelc")
                if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
                try FileManager.default.moveItem(at: compiled, to: destination)
            }
            let tokenDestination = root.appendingPathComponent("tokenizer.json")
            try Data(contentsOf: artifacts.appendingPathComponent("tokenizer.json")).write(to: tokenDestination)
            try Data(LocalImageModel.revision.utf8).write(to: root.appendingPathComponent("ready"))
            print("PREPARED: exact hash-verified local model assets");return
        }
        let baselineResident = residentBytes()
        let baseline = footprint(), model = LocalImageModel(root: root)
        let labels = ["a photo of a dog","a photo of cats","a photo of a bicycle","a photo of a mountain","a screenshot of code","a red flower","dog","cats","bicycle","mountain","code screenshot","red flower"]
        var vectors: [[Float]] = [], textTimes: [Double] = [], imageTimes: [Double] = []
        for label in labels {
            let before = ProcessInfo.processInfo.systemUptime
            vectors.append(try await model.textEmbedding(label))
            textTimes.append(ProcessInfo.processInfo.systemUptime-before)
        }
        var report: [String: Any] = ["modelRevision": LocalImageModel.revision, "downloadBytes": LocalImageModel.downloadBytes, "baselineFootprintBytes": baseline, "baselineResidentBytes": baselineResident, "textSeconds": textTimes]
        var samples: [String: Any] = [:]
        for (name, target, rawTarget) in [("dog",0,6),("cats",1,7)] {
            let before = ProcessInfo.processInfo.systemUptime
            let image = try await model.imageEmbedding(artifacts.appendingPathComponent(name+".jpg"))
            imageTimes.append(ProcessInfo.processInfo.systemUptime-before)
            let scores = vectors.map { zip($0,image).reduce(Float(0)) { $0+$1.0*$1.1 } }
            precondition(scores[0..<6].enumerated().max(by: { $0.element < $1.element })!.offset == target, "Native image-caption quality failed: \(name) \(scores)")
            precondition(scores[6..<12].max() == scores[rawTarget] && scores[rawTarget] >= 0.22, "Native raw query/threshold failed: \(name) \(scores)")
            samples[name] = ["labels": labels,"similarities": scores]
        }
        report["samples"] = samples; report["imageSeconds"] = imageTimes; report["loadedFootprintBytes"] = footprint();report["loadedResidentBytes"] = residentBytes()
        let index = LocalImageIndex(url: root.appendingPathComponent("qa-vectors.sqlite"))
        defer { try? FileManager.default.removeItem(at: root.appendingPathComponent("qa-vectors.sqlite")) }
        var ids = Set<UUID>();let vector = vectors[0]
        let indexingStarted = ProcessInfo.processInfo.systemUptime
        for _ in 0..<5_000 { let id = UUID();ids.insert(id);try await index.insert(id, stamp: "fixture", vector: vector) }
        report["syntheticVectorInsert5000Seconds"] = ProcessInfo.processInfo.systemUptime-indexingStarted
        var timings: [Double] = []
        for _ in 0..<20 {
            let start = ProcessInfo.processInfo.systemUptime
            let results = try await index.matches(vector, eligible: ids)
            precondition(results.count == 40)
            timings.append(ProcessInfo.processInfo.systemUptime-start)
        }
        report["vectorSearch5000Seconds"] = timings;report["peakObservedFootprintBytes"] = footprint()
        try await index.remove();await model.unload();try await Task.sleep(for: .seconds(1))
        report["afterUnloadFootprintBytes"] = footprint();report["afterUnloadResidentBytes"] = residentBytes()
        report["scope"] = "Two public documentation images, raw/caption queries and 5000 synthetic vectors on this Mac. Not a broad image accuracy or reference-hardware campaign. Process memory excludes separate Core ML/ANE service memory and is not whole-system model memory."
        let data = try JSONSerialization.data(withJSONObject: report,options: [.prettyPrinted,.sortedKeys])
        try data.write(to: artifacts.appendingPathComponent("native-model-verification.json"));print(String(decoding: data,as: UTF8.self))
    }
}
