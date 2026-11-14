import Foundation
import FluidAudio
import CryptoKit

enum VoiceModelStorage {
    static let asrRevision = "ee09c569f73759e6d44c9bd16766f477b2b36d39"
    static let speakerRevision = "df2625ac79a7ac6b65ad868fee6d80f320da4232"
    static let asrBytes: Int64 = 464_413_247
    static let speakerBytes: Int64 = 21_599_417
    static let asrFolder = Repo.parakeetV2.folderName
    static let speakerFolder = Repo.diarizer.folderName
    static let asrNames = ["Preprocessor", "Encoder", "Decoder", "JointDecision"]
    static let speakerNames = ["Segmentation", "FBank", "Embedding", "PldaRho"]
    static var supportsSpeakers: Bool { if #available(macOS 15, *) { return true }; return false }

    static func configure(allowDownloads: Bool) {
        ModelRegistry.baseURL = "https://huggingface.co"
        ModelRegistry.repoOverrides = [:]
        ModelRegistry.revisionOverrides = [Repo.parakeetV2.remotePath: asrRevision, Repo.diarizer.remotePath: speakerRevision]
        ModelHub.offlineMode = !allowDownloads
    }

    static func status(_ directory: URL) -> VoiceTranscriptionAvailability {
        let speech = ready(directory, speakers: false), speakers = ready(directory, speakers: true)
        let missing = (speech ? 0 : asrBytes) + (speakers || !supportsSpeakers ? 0 : speakerBytes)
        return VoiceTranscriptionAvailability(helperAvailable: true, speechModelsReady: speech,
            speakerModelsReady: speakers, supportsSpeakers: supportsSpeakers,
            estimatedDownloadBytes: missing, installedBytes: installedBytes(directory),
            message: supportsSpeakers ? nil : "English transcription is available. Speaker detection requires macOS 15 or later.")
    }

    static func ready(_ directory: URL, speakers: Bool) -> Bool {
        let folder = directory.appendingPathComponent(speakers ? speakerFolder : asrFolder)
        let marker = directory.appendingPathComponent(speakers ? "speakers-ready.json" : "english-ready.json")
        guard let data = try? Data(contentsOf: marker),
              let value = try? JSONDecoder().decode(ModelReceipt.self, from: data),
              value.revision == (speakers ? speakerRevision : asrRevision) else { return false }
        return (speakers ? VoiceModelFiles.speakers : VoiceModelFiles.english).allSatisfy { entry in
            guard let values = try? folder.appendingPathComponent(entry.path).resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]) else { return false }
            return values.isRegularFile == true && Int64(values.fileSize ?? -1) == entry.bytes
        }
    }

    static func install(_ directory: URL, speakers: Bool, emit: @escaping @Sendable (VoiceHelperEvent) -> Void) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let wantsSpeakers = speakers && supportsSpeakers
        if !ready(directory, speakers: false) {
            let denominator = Double(asrBytes + (wantsSpeakers ? speakerBytes : 0))
            try await ModelHub.download(.parakeetV2, to: directory, progressHandler: { update in
                emit(VoiceHelperEvent(kind: "progress", progress: VoiceTranscriptionProgress(phase: "download",
                    message: "Downloading English speech models", fraction: min(1, update.fractionCompleted * 2) * Double(asrBytes) / denominator,
                    totalBytes: Int64(denominator))))
            })
            // The SDK's convenience vocabulary fallback resolves main. Fetch the
            // pinned vocabulary explicitly instead, before any inference loader.
            let vocab = directory.appendingPathComponent(asrFolder + "/parakeet_vocab.json")
            let url = try ModelRegistry.resolveModel(Repo.parakeetV2.remotePath, "parakeet_vocab.json", revision: asrRevision)
            let data = try await ModelHub.fetchFile(from: url, description: "English vocabulary")
            try data.write(to: vocab, options: .atomic)
            emit(VoiceHelperEvent(kind: "progress", progress: VoiceTranscriptionProgress(phase: "verifying", message: "Verifying English model checksums")))
            try verifyFiles(directory, speakers: false)
            try writeReceipt(directory, speakers: false)
        }
        try Task.checkCancellation()
        if wantsSpeakers && !ready(directory, speakers: true) {
            try await ModelHub.download(.diarizer, to: directory, variant: "offline", progressHandler: { update in
                emit(VoiceHelperEvent(kind: "progress", progress: VoiceTranscriptionProgress(phase: "download",
                    message: "Downloading speaker detection models", fraction: min(1, update.fractionCompleted * 2))))
            })
            emit(VoiceHelperEvent(kind: "progress", progress: VoiceTranscriptionProgress(phase: "verifying", message: "Verifying speaker model checksums")))
            try verifyFiles(directory, speakers: true)
            try writeReceipt(directory, speakers: true)
        }
        guard ready(directory, speakers: false), !wantsSpeakers || ready(directory, speakers: true) else {
            throw VoiceTranscriptionFailure(code: "model_incomplete", message: "The model download is incomplete. Retry setup to resume it.")
        }
        emit(VoiceHelperEvent(kind: "progress", progress: VoiceTranscriptionProgress(phase: "ready", message: "Local speech models are ready", fraction: 1)))
    }

    private struct ModelReceipt: Codable { let revision: String; let sdk: String }
    private static func verifyFiles(_ directory: URL, speakers: Bool) throws {
        let folder = directory.appendingPathComponent(speakers ? speakerFolder : asrFolder)
        for entry in speakers ? VoiceModelFiles.speakers : VoiceModelFiles.english {
            try Task.checkCancellation()
            let url = folder.appendingPathComponent(entry.path), handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var sha256 = SHA256(), sha1 = Insecure.SHA1(), count: Int64 = 0
            if !entry.usesSHA256 { sha1.update(data: Data("blob \(entry.bytes)\0".utf8)) }
            while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
                try Task.checkCancellation(); count += Int64(data.count)
                if entry.usesSHA256 { sha256.update(data: data) } else { sha1.update(data: data) }
            }
            let digest = entry.usesSHA256 ? sha256.finalize().map { String(format: "%02x", $0) }.joined()
                : sha1.finalize().map { String(format: "%02x", $0) }.joined()
            guard count == entry.bytes, digest == entry.hash else {
                // Remove only the corrupt downloaded model file so setup can
                // resume correctly; never touch a recording or another cache.
                try? FileManager.default.removeItem(at: url)
                throw VoiceTranscriptionFailure(code: "model_integrity", message: "A downloaded speech model did not pass verification. Retry setup to repair it.")
            }
        }
    }
    private static func writeReceipt(_ directory: URL, speakers: Bool) throws {
        let receipt = ModelReceipt(revision: speakers ? speakerRevision : asrRevision, sdk: "0.17.7")
        try JSONEncoder().encode(receipt).write(to: directory.appendingPathComponent(speakers ? "speakers-ready.json" : "english-ready.json"), options: .atomic)
    }
    private static func installedBytes(_ directory: URL) -> Int64 {
        guard let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                                                        options: [.skipsHiddenFiles]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files {
            if let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }
}
