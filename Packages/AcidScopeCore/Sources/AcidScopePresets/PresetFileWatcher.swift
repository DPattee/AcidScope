import CoreServices
import Foundation

/// Watches preset folders for `.milk` file changes using macOS `FSEvents` with debouncing.
public final class PresetFileWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.acidscope.presets.fsevents")
    private let queueKey = DispatchSpecificKey<Void>()
    private var stream: FSEventStreamRef?
    private var watchedPaths: [String] = []
    private var debounceWorkItem: DispatchWorkItem?
    private let onChange: @Sendable () -> Void

    public init(onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
        queue.setSpecific(key: queueKey, value: ())
    }

    deinit {
        stop()
    }

    public func watch(directories: [URL]) {
        performOnQueueSync {
            var seen = Set<String>()
            var paths: [String] = []
            for directory in directories {
                let resolvedPath = directory.standardizedFileURL.resolvingSymlinksInPath().path
                guard FileManager.default.fileExists(atPath: resolvedPath),
                      seen.insert(resolvedPath).inserted else {
                    continue
                }
                paths.append(resolvedPath)
            }
            if paths == self.watchedPaths && (paths.isEmpty || self.stream != nil) {
                return
            }

            stopOnQueue()
            guard !paths.isEmpty else { return }

            var context = FSEventStreamContext(
                version: 0,
                info: Unmanaged.passUnretained(self).toOpaque(),
                retain: nil,
                release: nil,
                copyDescription: nil
            )

            let callback: FSEventStreamCallback = { _, info, numEvents, eventPaths, eventFlags, _ in
                guard let info else { return }
                let watcher = Unmanaged<PresetFileWatcher>.fromOpaque(info).takeUnretainedValue()
                let paths = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as NSArray
                let structuralFlags = FSEventStreamEventFlags(
                    kFSEventStreamEventFlagMustScanSubDirs
                    | kFSEventStreamEventFlagUserDropped
                    | kFSEventStreamEventFlagKernelDropped
                    | kFSEventStreamEventFlagRootChanged
                    | kFSEventStreamEventFlagMount
                    | kFSEventStreamEventFlagUnmount
                )
                let isDirFlag = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir)
                let rootDirDestructiveFlags = FSEventStreamEventFlags(
                    kFSEventStreamEventFlagItemRemoved
                    | kFSEventStreamEventFlagItemRenamed
                )
                let count = min(numEvents, paths.count)
                var shouldRescan = false
                for index in 0..<count {
                    let flags = eventFlags[index]
                    if (flags & structuralFlags) != 0 {
                        shouldRescan = true
                        break
                    }
                    guard let path = paths[index] as? String else { continue }
                    if (flags & isDirFlag) != 0 {
                        // Ignore benign metadata/creation events on the watched root itself
                        // (e.g., mkdir right before watch() or mtime updates from non-.milk files).
                        if watcher.watchedPaths.contains(path) {
                            if (flags & rootDirDestructiveFlags) != 0 {
                                shouldRescan = true
                                break
                            }
                        } else {
                            shouldRescan = true
                            break
                        }
                    } else if path.lowercased().hasSuffix(".milk") {
                        shouldRescan = true
                        break
                    }
                }
                guard shouldRescan else { return }
                watcher.scheduleDebouncedCallback()
            }

            guard let created = FSEventStreamCreate(
                kCFAllocatorDefault,
                callback,
                &context,
                paths as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                0.3,
                FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes)
            ) else {
                return
            }

            FSEventStreamSetDispatchQueue(created, queue)
            FSEventStreamStart(created)
            self.stream = created
            self.watchedPaths = paths
        }
    }

    public func stop() {
        performOnQueueSync {
            stopOnQueue()
        }
    }

    private func performOnQueueSync(_ block: () -> Void) {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            block()
        } else {
            queue.sync(execute: block)
        }
    }

    private func stopOnQueue() {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
        watchedPaths = []
    }

    private func scheduleDebouncedCallback() {
        debounceWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.onChange()
        }
        debounceWorkItem = item
        queue.asyncAfter(deadline: .now() + 0.3, execute: item)
    }
}
