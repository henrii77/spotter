import CoreServices
import Foundation

/// Calls back on the main queue whenever anything changes under the given directories, via FSEvents.
/// Lets the app index be rebuilt only when apps were added, removed or moved, instead of on every open.
final class DirectoryWatcher {
    let paths: [String]
    private let onEvents: ([String], Bool) -> Void
    private var stream: FSEventStreamRef?

    convenience init?(paths: [String], latency: TimeInterval = 0.5, onChange: @escaping () -> Void) {
        self.init(paths: paths, latency: latency, fileEvents: false) { _, _ in onChange() }
    }

    init?(paths: [String], latency: TimeInterval = 0.5, fileEvents: Bool,
          onEvents: @escaping ([String], Bool) -> Void) {
        self.paths = paths
        self.onEvents = onEvents
        guard !paths.isEmpty else { return nil }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, raw, flags, _ in
            guard let info else { return }
            let paths = unsafeBitCast(raw, to: NSArray.self) as? [String] ?? []
            let lost = UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged)
            let rescan = (0..<count).contains { flags[$0] & lost != 0 }
            Unmanaged<DirectoryWatcher>.fromOpaque(info).takeUnretainedValue().onEvents(paths, rescan)
        }
        guard let stream = FSEventStreamCreate(nil, callback, &context, paths as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency,
                                               FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | (fileEvents ? kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot : 0))) else { return nil }
        FSEventStreamSetDispatchQueue(stream, .main)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        self.stream = stream
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
