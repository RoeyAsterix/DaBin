import Foundation
import CryptoKit

/// Replacements use complete versioned originals; this journal only retires
/// an unreferenced file after Core Data has atomically selected the live PDF.
struct ReMarkableReplacementReceipt: Codable {
    let id: UUID
    let captureID: UUID
    let capturedAt: Date
    let captureDay: String
    let utcOffset: Int
    let oldPath: String
    let oldFilename: String
    let newPath: String
    let newFilename: String
    let stagingPath: String
    let oldSHA256: String
    var newSHA256: String?
}

struct ReMarkableSyncEntry: Codable {
    let captureID: UUID
    var fingerprint: String
}

/// Missing capture IDs are durable tombstones: a user's removal is never
/// reversed merely because the same notebook remains in the source library.
struct ReMarkableSyncManifest: Codable {
    var version = 1
    var entries: [String: ReMarkableSyncEntry] = [:]
}

enum ReMarkableSyncPersistence {
    static func namespace(for folder: URL) -> String {
        // A folder rename or a system /var alias must not create a new
        // library. Prefer filesystem identity, with canonical path fallback
        // for providers that do not expose a stable resource identifier.
        let values = try? folder.resourceValues(forKeys: [.fileResourceIdentifierKey, .volumeUUIDStringKey])
        let identity: Data
        if let resource = identifierBytes(values?.fileResourceIdentifier), let volume = values?.volumeUUIDString {
            var bytes = Data("filesystem:\(volume):".utf8)
            bytes.append(resource); identity = bytes
        } else {
            identity = Data("path:\(folder.standardizedFileURL.resolvingSymlinksInPath().path)".utf8)
        }
        return SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined()
    }

    private static func identifierBytes(_ value: Any?) -> Data? {
        if let bytes = value as? Data { return bytes }
        if let number = value as? NSNumber { return Data(number.stringValue.utf8) }
        if let text = value as? String { return Data(text.utf8) }
        return nil
    }

    static func marker(library: String, notebookID: String) -> String {
        let component = Data(notebookID.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
        return "dabin-remarkable://\(library)/\(component)"
    }

    static func manifestURL(root: URL, library: String) throws -> URL {
        guard library.count == 64, library.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else {
            throw CaptureStoreError.invalidManagedPath
        }
        let folder = root.appendingPathComponent("ReMarkable", isDirectory: true)
        try OriginalFileStorage.ensurePrivateDirectory(folder)
        return folder.appendingPathComponent("library-\(library).json")
    }

    static func load(root: URL, library: String) throws -> ReMarkableSyncManifest {
        let url = try manifestURL(root: root, library: library)
        guard FileManager.default.fileExists(atPath: url.path) else { return ReMarkableSyncManifest() }
        try OriginalFileStorage.validateRegularFile(url)
        guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= 8_388_608 else {
            throw CaptureStoreError.invalidOriginal("The reMarkable sync receipt is too large.")
        }
        let value = try JSONDecoder().decode(ReMarkableSyncManifest.self, from: LocalMetadataReader.read(url, maximumBytes: 8_388_608))
        guard value.version == 1, value.entries.count <= 20_000,
              value.entries.allSatisfy({ $0.key.count <= 4_096 && $0.value.fingerprint.count <= 256 }) else {
            throw CaptureStoreError.invalidOriginal("The reMarkable sync receipt is unsupported.")
        }
        return value
    }

    static func save(_ value: ReMarkableSyncManifest, root: URL, library: String) throws {
        guard value.entries.count <= 20_000,
              value.entries.allSatisfy({ $0.key.count <= 4_096 && $0.value.fingerprint.count <= 256 }) else {
            throw CaptureStoreError.invalidOriginal("The reMarkable sync receipt exceeds its supported size.")
        }
        let url = try manifestURL(root: root, library: library)
        if FileManager.default.fileExists(atPath: url.path) { try OriginalFileStorage.validateRegularFile(url) }
        let data = try JSONEncoder().encode(value)
        guard data.count <= 8_388_608 else { throw CaptureStoreError.invalidOriginal("The reMarkable sync receipt is too large.") }
        try data.write(to: url, options: .atomic)
    }
}
