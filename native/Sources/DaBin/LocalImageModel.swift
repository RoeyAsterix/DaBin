import CoreML
import CryptoKit
import Foundation
import ImageIO
import CoreVideo

/// All model inference is serialized away from the main actor. Only this actor
/// holds the encoders; disabling search or idling releases their working memory.
actor LocalImageModel {
    enum ModelError: LocalizedError {
        case unavailable, invalidAsset, invalidImage
        var errorDescription: String? {
            switch self {
            case .unavailable: "Download the local image model to search image contents."
            case .invalidAsset: "The image model could not be verified. Remove it and download again."
            case .invalidImage: "This saved image could not be read."
            }
        }
    }
    static let revision = "tinyclip-39m-07a4b0bc-coreml-v1"
    struct Asset: Sendable {
        let path: String
        let name: String
        let size: Int
        let sha256: String
    }
    // Fixed paths, byte budgets and hashes. A server-provided path is never extracted.
    static let assets: [Asset] = [
        .init(path: "image.mlpackage/Manifest.json", name: "image-Manifest.json", size: 617, sha256: "7c61cbaf9f84b5c880376a0ddcdf6684859a5437551355b8bc869810187f355f"),
        .init(path: "image.mlpackage/Data/com.apple.CoreML/model.mlmodel", name: "image-model.mlmodel", size: 150809, sha256: "10d03de2c29c07d9eec7b4d857e933f1bb83b5473ae64dc7876c90e6b69ee275"),
        .init(path: "image.mlpackage/Data/com.apple.CoreML/weights/weight.bin", name: "image-weights.bin", size: 77188736, sha256: "f9fc918157f3d6ff3f51214eb6033cee777795cf68355fe9a9025e55e453b1e6"),
        .init(path: "text.mlpackage/Manifest.json", name: "text-Manifest.json", size: 617, sha256: "51b7a7099cfc5bf809692ea082885070881d955dcb1b1779b3fd7f34647f04f6"),
        .init(path: "text.mlpackage/Data/com.apple.CoreML/model.mlmodel", name: "text-model.mlmodel", size: 81560, sha256: "5b7744e18d65d4be16dad5ba7b9cfe78912940dba89e7114e85ed6d769de2f37"),
        .init(path: "text.mlpackage/Data/com.apple.CoreML/weights/weight.bin", name: "text-weights.bin", size: 89047168, sha256: "71b0b55b4cc5e1898b69266ade691095016db65d3c01a17a26b0532b81aa3e50"),
        .init(path: "tokenizer.json", name: "tokenizer.json", size: 2224041, sha256: "b556ac8c99757ffb677208af34bc8c6721572114111a6e0aaf5fa69ff0b8d842")]
    static var downloadBytes: Int { assets.reduce(0) { $0+$1.size } }
    private let root: URL
    private var image: MLModel?
    private var text: MLModel?
    private var tokenizer: LocalImageTokenizer?
    init(root: URL) { self.root = root }
    func unload() { image = nil; text = nil; tokenizer = nil }
    func available() -> Bool {
        let marker = root.appendingPathComponent("ready")
        guard (try? marker.resourceValues(forKeys: [.fileSizeKey]).fileSize) == Self.revision.utf8.count,
              (try? String(contentsOf: marker, encoding: .utf8)) == Self.revision else { return false }
        return ["image", "text"].allSatisfy { FileManager.default.fileExists(atPath: root.appendingPathComponent($0+".mlmodelc").path) }
    }

    func install(progress: @Sendable (Int) async -> Void) async throws {
        guard !available() else { return }
        let fm = FileManager.default
        let staging = root.deletingLastPathComponent().appendingPathComponent("download-"+UUID().uuidString)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil; configuration.timeoutIntervalForResource = 600
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var received = 0
        for asset in Self.assets {
            try Task.checkCancellation()
            let url = URL(string: "https://github.com/RoeyAsterix/DaBin/releases/download/local-image-search-v1/"+asset.name)!
            let (temporary, response) = try await session.download(from: url)
            defer { try? fm.removeItem(at: temporary) }
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  (try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize) == asset.size else { throw ModelError.invalidAsset }
            let data = try Data(contentsOf: temporary, options: .mappedIfSafe)
            guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == asset.sha256 else { throw ModelError.invalidAsset }
            let destination = staging.appendingPathComponent(asset.path)
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: temporary, to: destination)
            received += asset.size; await progress(received)
        }
        try Task.checkCancellation()
        for name in ["image", "text"] {
            let compiled = try await MLModel.compileModel(at: staging.appendingPathComponent(name+".mlpackage"))
            try fm.moveItem(at: compiled, to: staging.appendingPathComponent(name+".mlmodelc"))
            try fm.removeItem(at: staging.appendingPathComponent(name+".mlpackage"))
        }
        try Data(Self.revision.utf8).write(to: staging.appendingPathComponent("ready"), options: .atomic)
        try Task.checkCancellation()
        if fm.fileExists(atPath: root.path) { try fm.removeItem(at: root) }
        try fm.moveItem(at: staging, to: root)
        var excluded = root; var values = URLResourceValues(); values.isExcludedFromBackup = true
        try? excluded.setResourceValues(values)
    }
    func remove() throws {
        unload()
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }
    func textEmbedding(_ query: String) throws -> [Float] {
        guard available() else { throw ModelError.unavailable }
        if tokenizer == nil { tokenizer = try LocalImageTokenizer(data: Data(contentsOf: root.appendingPathComponent("tokenizer.json"))) }
        if text == nil { text = try load("text") }
        let tokens = tokenizer!.encode(query)
        let input = try MLMultiArray(shape: [1,77], dataType: .int32)
        for (index, value) in tokens.enumerated() { input[index] = NSNumber(value: value) }
        let result = try prediction(text!, input: MLFeatureValue(multiArray: input), name: "tokens")
        // A query keeps only its 2 KB vector while images are indexed.
        text = nil; tokenizer = nil
        return result
    }
    func imageEmbedding(_ url: URL) throws -> [Float] {
        guard available() else { throw ModelError.unavailable }
        if image == nil { image = try load("image") }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1_024] as CFDictionary) else { throw ModelError.invalidImage }
        // CLIP uses a square center crop, not a stretched thumbnail. Decode is bounded.
        let side = min(picture.width, picture.height)
        guard let crop = picture.cropping(to: CGRect(x: (picture.width-side)/2, y: (picture.height-side)/2, width: side, height: side)) else { throw ModelError.invalidImage }
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, 224, 224, kCVPixelFormatType_32ARGB,
            [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary, &buffer) == kCVReturnSuccess,
              let buffer else { throw ModelError.invalidImage }
        CVPixelBufferLockBaseAddress(buffer, []); defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: 224, height: 224, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue) else { throw ModelError.invalidImage }
        context.interpolationQuality = .high
        context.draw(crop, in: CGRect(x: 0,y: 0,width: 224,height: 224))
        return try prediction(image!, input: MLFeatureValue(pixelBuffer: buffer), name: "image")
    }
    private func load(_ name: String) throws -> MLModel {
        let configuration = MLModelConfiguration(); configuration.computeUnits = .cpuAndNeuralEngine
        return try MLModel(contentsOf: root.appendingPathComponent(name+".mlmodelc"), configuration: configuration)
    }
    private func prediction(_ model: MLModel, input: MLFeatureValue, name: String) throws -> [Float] {
        let result = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: [name: input]))
        guard let value = result.featureValue(for: "embedding")?.multiArrayValue, value.count == 512 else { throw ModelError.invalidAsset }
        let vector = (0..<512).map { value[$0].floatValue }
        guard vector.allSatisfy(\.isFinite) else { throw ModelError.invalidAsset }
        return vector
    }
}
