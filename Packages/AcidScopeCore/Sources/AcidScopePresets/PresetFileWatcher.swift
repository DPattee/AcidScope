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

            let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
                guard let info else { return }
                let watcher = Unmanaged<PresetFileWatcher>.fromOpaque(info).takeUnretainedValue()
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
