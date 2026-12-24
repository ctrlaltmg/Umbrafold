import CoreServices
import Foundation

/// Reports changes in a folder shortly after they happen.
@MainActor
final class FolderWatcher {
    enum Change {
        /// These paths changed, relative to the folder.
        case items([String])
        /// Something changed, but the system lost track of what.
        case unknown
    }

    private let root: String
    private let onChange: (Change) -> Void
    private var stream: FSEventStreamRef?

    /// - Parameter root: the folder, without symbolic links. That's how the system reports paths.
    init?(root: String, onChange: @escaping (Change) -> Void) {
        self.root = root
        self.onChange = onChange

        var context = FSEventStreamContext()
        context.info = Unmanaged.passUnretained(self).toOpaque()
        let flags =
            kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer
            | kFSEventStreamCreateFlagWatchRoot
        stream = FSEventStreamCreate(
            nil,
            { _, info, count, paths, flags, _ in
                guard let info else { return }
                let paths = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
                let flags = Array(UnsafeBufferPointer(start: flags, count: count))
                // The stream delivers on the main queue, and stop() ends it before the watcher goes away.
                MainActor.assumeIsolated {
                    Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue().handle(paths, flags)
                }
            },
            &context,
            [root] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.05,
            FSEventStreamCreateFlags(flags)
        )
        guard let stream else { return nil }
        FSEventStreamSetDispatchQueue(stream, .main)
        guard FSEventStreamStart(stream) else {
            stop()
            return nil
        }
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    private func handle(_ paths: [String], _ flags: [FSEventStreamEventFlags]) {
        let lostTrack = FSEventStreamEventFlags(
            kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
                | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged
                | kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount
        )
        guard flags.allSatisfy({ $0 & lostTrack == 0 }), paths.allSatisfy({ Paths.isInside($0, root) }) else {
            return onChange(.unknown)
        }
        onChange(.items(paths.map { String($0.dropFirst(root.count + 1)) }))
    }
}
