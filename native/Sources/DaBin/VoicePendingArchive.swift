import Foundation
import Darwin

/// A destination receipt is written before opening audio devices. Recoverable
/// recordings live outside the final archive until a journalled import commits.
struct VoicePendingSession: Codable, Identifiable {
    let id: UUID
    var title: String
    var projectName: String?
    let parentTaskID: UUID?
    let includeMicrophone: Bool
    let createdAt: Date
    var audioDirectoryName: String?
    var savedCaptureID: UUID?
    var meeting: MeetingNotes?
    var memoComments: [MeetingNote]?
    var includeSystemAudio: Bool? // Older receipts always included Mac audio.
}

struct VoicePendingArchive {
    static let maximumReceiptBytes = 32_767
    let root: URL

    init(archiveRoot: URL) { root = archiveRoot.appendingPathComponent("VoicePending", isDirectory: true) }

    func directory(for id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }

    func create(title: String, project: String?, parentTaskID: UUID?, includeMicrophone: Bool, includeSystemAudio: Bool = true, meeting: MeetingNotes? = nil) throws -> VoicePendingSession {
        try OriginalFileStorage.ensurePrivateDirectory(root)
        let session = VoicePendingSession(id: UUID(), title: String(title.prefix(500)), projectName: project,
            parentTaskID: parentTaskID, includeMicrophone: includeMicrophone, createdAt: Date(), meeting: meeting, includeSystemAudio: includeSystemAudio)
        try OriginalFileStorage.ensurePrivateDirectory(directory(for: session.id), withIntermediateDirectories: false)
        try save(session)
        return session
    }

    func save(_ session: VoicePendingSession) throws {
        let folder = directory(for: session.id)
        try OriginalFileStorage.ensurePrivateDirectory(folder, withIntermediateDirectories: false)
        let url = folder.appendingPathComponent("Destination.json")
        if FileManager.default.fileExists(atPath: url.path) { try OriginalFileStorage.validateRegularFile(url) }
        let bytes = try JSONEncoder().encode(session)
        guard bytes.count <= Self.maximumReceiptBytes else {
            throw CaptureStoreError.invalidOriginal("The recording recovery receipt exceeds its 32 KiB metadata limit. Existing recording files and recovery details were kept.")
        }
        try bytes.write(to: url, options: .atomic)
    }

    func discover() throws -> [VoicePendingSession] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        try OriginalFileStorage.ensurePrivateDirectory(root)
        let folders = try FileManager.default.contentsOfDirectory(at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        var sessions: [VoicePendingSession] = []
        // Bound admission; no recurring archive scans or traversal of models.
        for folder in folders.prefix(100) {
            guard let id = UUID(uuidString: folder.lastPathComponent),
                  (try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]))?.isDirectory == true,
                  (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true else { continue }
            let url = folder.appendingPathComponent("Destination.json")
            do {
                try OriginalFileStorage.validateRegularFile(url)
                let bytes = try LocalMetadataReader.read(url, maximumBytes: Self.maximumReceiptBytes)
                let session = try JSONDecoder().decode(VoicePendingSession.self, from: bytes)
                guard session.id == id, session.title.count <= 500, session.meeting?.isValid ?? true,
                      session.memoComments.map(MeetingNote.validList) ?? true,
                      session.meeting == nil || session.memoComments == nil,
                      session.audioDirectoryName.map(VoiceAudioRecording.isSessionDirectoryName) ?? true else { continue }
                if try audioDirectory(for: session) != nil { sessions.append(session) }
            } catch { continue } // Keep damaged/unknown data; never delete it during discovery.
        }
        return sessions.sorted { $0.createdAt < $1.createdAt }
    }

    func audioDirectory(for session: VoicePendingSession) throws -> URL? {
        let parent = directory(for: session.id)
        guard FileManager.default.fileExists(atPath: parent.path) else { return nil }
        try OriginalFileStorage.ensurePrivateDirectory(parent, withIntermediateDirectories: false)
        let candidates = try FileManager.default.contentsOfDirectory(at: parent,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return candidates.first { child in
            guard VoiceAudioRecording.isSessionDirectoryName(child.lastPathComponent),
                  session.audioDirectoryName.map({ $0 == child.lastPathComponent }) ?? true,
                  let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
            return values.isDirectory == true && values.isSymbolicLink != true
        }
    }

    func removeCommitted(_ session: VoicePendingSession) throws {
        guard session.savedCaptureID != nil else { return }
        let folder = directory(for: session.id)
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try OriginalFileStorage.ensurePrivateDirectory(folder, withIntermediateDirectories: false)
        try FileManager.default.removeItem(at: folder)
    }

    /// Permission denial can happen before the recorder creates its child.
    /// Remove only that exact empty setup; unknown files and audio always stay.
    @discardableResult func removeEmptySetup(_ session: VoicePendingSession) throws -> Bool {
        guard session.savedCaptureID == nil, session.audioDirectoryName == nil else { return false }
        let folder = directory(for: session.id)
        guard FileManager.default.fileExists(atPath: folder.path) else { return false }
        try OriginalFileStorage.ensurePrivateDirectory(folder, withIntermediateDirectories: false)
        let destination = folder.appendingPathComponent("Destination.json")
        let children = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        guard children.count == 1, children[0].lastPathComponent == "Destination.json" else { return false }
        try OriginalFileStorage.validateRegularFile(destination)
        let bytes = try LocalMetadataReader.read(destination, maximumBytes: Self.maximumReceiptBytes)
        let stored = try JSONDecoder().decode(VoicePendingSession.self, from: bytes)
        guard stored.id == session.id, stored.audioDirectoryName == nil, stored.savedCaptureID == nil else { return false }
        try FileManager.default.removeItem(at: destination)
        // rmdir is atomic and refuses a directory that gained any new content;
        // recursive deletion here could destroy a late recording or unknown file.
        if rmdir(folder.path) == 0 { return true }
        try? bytes.write(to: destination, options: .withoutOverwriting)
        return false
    }
}
