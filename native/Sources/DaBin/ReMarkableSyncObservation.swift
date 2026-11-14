import Foundation
import CoreServices

/// FSEvents coalesces writes in the selected library. There is no repeating
/// scan or idle polling timer. The controller debounces events and rechecks
/// fingerprints before rendering changed notebooks.
@MainActor final class ReMarkableDirectoryObservation {
    private var stream: FSEventStreamRef?
    private let onChange: @MainActor () -> Void
    var isWatching: Bool { stream != nil }

    init(folder: URL, onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        var context = FSEventStreamContext(version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes)
        stream = FSEventStreamCreate(kCFAllocatorDefault, { _, context, count, rawPaths, flags, _ in
            guard let context else { return }
            let paths = Unmanaged<CFArray>.fromOpaque(rawPaths).takeUnretainedValue() as? [String] ?? []
            let extensions = Set(["metadata", "content", "rm", "pdf", "png", "jpg", "jpeg", "pagedata"])
            let urgent = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs |
                kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged)
            let directoryChange = FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated |
                kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed)
            guard (0..<min(count, paths.count)).contains(where: { index in
                if flags[index] & urgent != 0 { return true }
                let components = paths[index].lowercased().split(separator: "/")
                if components.contains(where: { ["logs", "log", "cache", "caches", "templates"].contains(String($0)) }) { return false }
                if flags[index] & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir) != 0,
                   flags[index] & directoryChange != 0 { return true }
                return extensions.contains(URL(fileURLWithPath: paths[index]).pathExtension.lowercased())
            }) else { return }
            MainActor.assumeIsolated {
                Unmanaged<ReMarkableDirectoryObservation>.fromOpaque(context).takeUnretainedValue().onChange()
            }
        }, &context, [folder.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0, flags)
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .main)
            if !FSEventStreamStart(stream) { FSEventStreamInvalidate(stream); FSEventStreamRelease(stream); self.stream = nil }
        }
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream)
        }
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream)
        self.stream = nil
    }
}
