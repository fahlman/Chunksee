import CoreServices
import Foundation

/// Reports files changed under a world folder while the game plays it, using FSEvents. Events
/// arrive on the main queue about a second after the change, already coalesced by the system.
/// FSEvents has no Swift API, so this wraps the C one.
final class WorldWatcher {
    private var stream: FSEventStreamRef?
    private let box: Box

    /// The C callback can't capture context, so the folder and handler travel through `info` in a box.
    private final class Box {
        let folder: URL
        let handler: ([URL]) -> Void
        init(_ folder: URL, _ handler: @escaping ([URL]) -> Void) { self.folder = folder; self.handler = handler }
    }

    /// Starts watching `folder`; `handler` gets the changed files' URLs.
    init?(folder: URL, handler: @escaping ([URL]) -> Void) {
        box = Box(folder, handler)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(box).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let paths = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            let flags = Array(UnsafeBufferPointer(start: flags, count: count))
            // The stream's dispatch queue is the main queue.
            MainActor.assumeIsolated {
                let box = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
                box.handler(WorldWatcher.changedFiles(paths, flags: flags, in: box.folder))
            }
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes)
        guard let stream = FSEventStreamCreate(nil, callback, &context, [folder.path] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0, flags) else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    /// After a burst, macOS may name only a parent folder, or drop changes, and mark the notice
    /// MustScanSubDirs. Anything under the watched folder may have changed then, so report the folder itself.
    nonisolated static func changedFiles(_ paths: [String], flags: [FSEventStreamEventFlags], in folder: URL) -> [URL] {
        let rescan = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs)
        return zip(paths, flags).map { path, flags in flags & rescan == 0 ? URL(fileURLWithPath: path) : folder }
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    isolated deinit { stop() }
}
