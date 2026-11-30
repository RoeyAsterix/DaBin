import Foundation

/// A deliverable transfers its verified saved bytes or the original tool link.
/// Prompt-only AI captures return nil and retain normal caption-copy behavior.
/// Both native dragging and clipboard copying use this policy, so an unavailable
/// or changed historical file can never be mistaken for the recorded version.
@MainActor
enum AIWorkFileTransfer {
    enum Prepared {
        case saved(OutgoingFileSnapshot)
        case original(URL)
    }

    static func representsFile(_ capture: Capture) -> Bool {
        guard let work = capture.aiWork else { return false }
        return work.path != nil || work.outputID != nil
    }

    static func prepare(_ capture: Capture, source: URL?, stagingRoot: URL? = nil,
                        usedNames: inout Set<String>) throws -> Prepared? {
        guard representsFile(capture), let work = capture.aiWork else { return nil }
        if let expected = AIWorkFileRetention(capture: capture).expectedVerification, let source {
            let requested = try OutgoingFileSnapshot.exportFilename(capture.originalFilename ?? source.lastPathComponent)
            let name = uniqueFilename(requested, used: &usedNames)
            do {
                return .saved(try OutgoingFileSnapshot.prepare(source: source, filename: name,
                                                               stagingRoot: stagingRoot, expected: expected))
            } catch is CancellationError { throw CancellationError() }
            catch {
                guard let original = work.originalSourceURL else { throw error }
                return .original(original)
            }
        }
        guard let original = work.originalSourceURL else {
            throw CaptureClipboardError.missingSavedOriginal(capture.originalFilename ?? capture.title)
        }
        return .original(original)
    }

    /// Case and Unicode equivalents must remain distinct when a selection is
    /// pasted onto a case-insensitive volume. Preserve the user's item order.
    static func uniqueFilename(_ filename: String, used: inout Set<String>) -> String {
        func key(_ value: String) -> String { value.precomposedStringWithCanonicalMapping.lowercased() }
        if used.insert(key(filename)).inserted { return filename }
        var index = 2
        while true {
            let candidate = OutgoingFileSnapshot.boundedFilename(filename, suffix: " (\(index))")
            if used.insert(key(candidate)).inserted { return candidate }
            index += 1
        }
    }
}
