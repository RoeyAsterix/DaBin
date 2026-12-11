import CoreServices
import Foundation

/// A resumed conversation is appended to its original dated subdirectory.
/// Directory-level FSEvents notify for the whole selected tree, including those appends.
@MainActor final class CodexHistoryObservation {
    private var stream: FSEventStreamRef?
    private let onChange: @MainActor () -> Void

    init(folder: URL, onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        stream = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
            guard let info else { return }
            MainActor.assumeIsolated {
                Unmanaged<CodexHistoryObservation>.fromOpaque(info).takeUnretainedValue().onChange()
            }
        }, &context, [folder.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.75, FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .main)
            if !FSEventStreamStart(stream) {
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
                self.stream = nil
            }
        }
    }

    var isWatching: Bool { stream != nil }

    static func catchUpInterval(watching: Bool, importsSelected: Bool) -> DispatchTimeInterval {
        if watching { return .seconds(60) }
        return .seconds(importsSelected ? 5 : 15)
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}
