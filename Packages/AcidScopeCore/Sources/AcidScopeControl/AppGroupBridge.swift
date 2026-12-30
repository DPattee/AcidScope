import AcidScopeProtocol
import Darwin
import Foundation
import OSLog
import Synchronization
import WidgetKit

/// Abstraction over `WidgetCenter.shared.reloadAllTimelines()` so unit tests can verify debouncing deterministically.
public protocol WidgetTimelineReloader: Sendable {
    func reloadAllTimelines()
}

public struct SystemWidgetTimelineReloader: WidgetTimelineReloader {
    public init() {}

    public func reloadAllTimelines() {
        WidgetCenter.shared.reloadAllTimelines()
    }
}

public struct NoOpWidgetTimelineReloader: WidgetTimelineReloader {
    public init() {}

    public func reloadAllTimelines() {}
}

/// Bridges `AcidScopeAppController` state and thumbnails to the sandboxed `AcidScopeMacWidget`
/// extension via the shared App Group container, debounces `WidgetCenter` timeline reloads,
/// and watches `widget-commands/` as a fallback when the loopback HTTP API is unavailable.
public final class AppGroupBridge: @unchecked Sendable {
    private static let logger = Logger(subsystem: "com.acidscope.mac", category: "appgroup")

    private struct SendableWorkItem: @unchecked Sendable {
        let item: DispatchWorkItem

        func cancel() {
            item.cancel()
        }
    }

    private struct BridgeState {
        var revision: UInt64 = 0
        var lastWrittenRevision: UInt64 = 0
        var isStopped: Bool = false
        var lastState: WidgetSharedState?
        var hasThumbnail: Bool = false
        var thumbnailUpdatedAt: Date?
        var lastReloadUptime: TimeInterval?
        var pendingReloadWorkItem: SendableWorkItem?
        var pendingReloadToken: UInt64 = 0
        var watchSource: DispatchSourceFileSystemObject?
        var commandHandler: (@Sendable (WidgetCommand) -> Void)?
    }

    public let storage: WidgetAppGroupStorage?
    public let reloadMinInterval: TimeInterval
    public let commandMaxAge: TimeInterval

    private let reloader: any WidgetTimelineReloader
    private let stateBox = Mutex<BridgeState>(BridgeState())
    private let ioQueue = DispatchQueue(label: "com.acidscope.appgroup.io", qos: .userInitiated)
    private let watcherQueue = DispatchQueue(label: "com.acidscope.appgroup.watcher", qos: .userInitiated)
    private let reloadQueue = DispatchQueue(label: "com.acidscope.appgroup.reload", qos: .utility)

    public init(
        containerURL: URL? = Bundle.main.bundlePath.hasSuffix(".app")
            ? AcidScopeAppGroupConstants.defaultContainerURL()
            : nil,
        reloader: any WidgetTimelineReloader = Bundle.main.bundlePath.hasSuffix(".app")
            ? SystemWidgetTimelineReloader()
            : NoOpWidgetTimelineReloader(),
        reloadMinInterval: TimeInterval = 5.0,
        commandMaxAge: TimeInterval = 30.0
    ) {
        self.storage = containerURL.map { WidgetAppGroupStorage(containerURL: $0) }
        self.reloader = reloader
        self.reloadMinInterval = max(0.0, reloadMinInterval)
        self.commandMaxAge = max(1.0, commandMaxAge)
    }

    deinit {
        stopWatchingCommands()
        let workItem = stateBox.withLock { state -> SendableWorkItem? in
            let item = state.pendingReloadWorkItem
            state.pendingReloadWorkItem = nil
            return item
        }
        workItem?.cancel()
    }

    /// Writes `widget-state.json` atomically with a monotonic `stateRevision`,
    /// while throttling `WidgetCenter.shared.reloadAllTimelines()` via leading+trailing debounce.
    @discardableResult
    public func publishState(
        _ state: WidgetSharedState,
        forceReload: Bool = false,
        writeSynchronously: Bool = true
    ) -> WidgetSharedState {
        let prepared = stateBox.withLock { box -> WidgetSharedState in
            box.isStopped = !state.isRunning
            box.revision &+= 1
            var updated = state
            updated.stateRevision = box.revision
            if updated.hasThumbnail {
                box.hasThumbnail = true
                if let thumbDate = updated.thumbnailUpdatedAt {
                    box.thumbnailUpdatedAt = thumbDate
                }
            } else if box.hasThumbnail {
                updated.hasThumbnail = true
                updated.thumbnailUpdatedAt = box.thumbnailUpdatedAt
            }
            box.lastState = updated
            return updated
        }

        persistLatestState(synchronous: writeSynchronously)
        scheduleTimelineReload(force: forceReload)
        return prepared
    }

    /// Atomically writes `widget-thumb.jpg`, updates thumbnail metadata in `widget-state.json`,
    /// and optionally requests a throttled timeline reload.
    public func publishThumbnail(
        _ jpegData: Data,
        updatedAt: Date = Date(),
        forceReload: Bool = false,
        reloadTimeline: Bool = true
    ) {
        guard !jpegData.isEmpty else { return }
        guard !stateBox.withLock({ $0.isStopped }) else { return }

        ioQueue.sync {
            guard !stateBox.withLock({ $0.isStopped }) else { return }

            if let storage {
                do {
                    try storage.writeThumbnail(jpegData)
                } catch {
                    Self.logger.error("Failed to write widget-thumb.jpg: \(error.localizedDescription, privacy: .public)")
                    return
                }
            }

            let updatedState = stateBox.withLock { box -> WidgetSharedState? in
                guard !box.isStopped else { return nil }
                box.hasThumbnail = true
                box.thumbnailUpdatedAt = updatedAt
                guard var current = box.lastState else { return nil }
                box.revision &+= 1
                current.stateRevision = box.revision
                current.updatedAt = updatedAt
                current.hasThumbnail = true
                current.thumbnailUpdatedAt = updatedAt
                box.lastState = current
                return current.stateRevision > box.lastWrittenRevision ? current : nil
            }

            if let updatedState, let storage {
                do {
                    try storage.writeState(updatedState)
                    stateBox.withLock { box in
                        box.lastWrittenRevision = max(box.lastWrittenRevision, updatedState.stateRevision)
                    }
                } catch {
                    Self.logger.error("Failed to update widget-state.json thumbnail metadata: \(error.localizedDescription, privacy: .public)")
                }
            }
        }

        if reloadTimeline && !stateBox.withLock({ $0.isStopped }) {
            scheduleTimelineReload(force: forceReload)
        }
    }

    /// Cancels any pending throttled reload, synchronously persists `isRunning = false`,
    /// and immediately triggers a timeline reload bypassing the debounce interval.
    public func markHostStopped(state: WidgetSharedState) {
        let pendingWork = stateBox.withLock { box -> SendableWorkItem? in
            box.isStopped = true
            let item = box.pendingReloadWorkItem
            box.pendingReloadWorkItem = nil
            box.pendingReloadToken &+= 1
            box.revision &+= 1
            var stopped = state
            stopped.isRunning = false
            stopped.stateRevision = box.revision
            stopped.updatedAt = Date()
            if !stopped.hasThumbnail && box.hasThumbnail {
                stopped.hasThumbnail = true
                stopped.thumbnailUpdatedAt = box.thumbnailUpdatedAt
            }
            box.lastState = stopped
            box.lastReloadUptime = ProcessInfo.processInfo.systemUptime
            return item
        }

        pendingWork?.cancel()
        persistLatestState(synchronous: true)
        reloader.reloadAllTimelines()
    }

    private func persistLatestState(synchronous: Bool) {
        guard let storage else { return }
        let work: @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            let candidate = self.stateBox.withLock { box -> WidgetSharedState? in
                guard let latest = box.lastState, latest.stateRevision > box.lastWrittenRevision else {
                    return nil
                }
                return latest
            }
            guard let candidate else { return }
            do {
                try storage.writeState(candidate)
                self.stateBox.withLock { box in
                    box.lastWrittenRevision = max(box.lastWrittenRevision, candidate.stateRevision)
                }
            } catch {
                Self.logger.error("Failed to write widget-state.json: \(error.localizedDescription, privacy: .public)")
            }
        }

        if synchronous {
            ioQueue.sync(execute: work)
        } else {
            ioQueue.async(execute: work)
        }
    }

    /// Starts watching `widget-commands/` for fallback command JSON files written by the widget extension.
    public func startWatchingCommands(handler: @escaping @Sendable (WidgetCommand) -> Void) {
        guard let storage else { return }

        stopWatchingCommands()

        let commandsDir = storage.commandsDirectoryURL
        let fm = FileManager.default
        do {
            try fm.createDirectory(
                at: commandsDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: commandsDir.path)
        } catch {
            Self.logger.error("Failed to create widget-commands directory: \(error.localizedDescription, privacy: .public)")
            return
        }

        let fd = open(commandsDir.path, O_EVTONLY)
        guard fd >= 0 else {
            Self.logger.error("Failed to open widget-commands directory for watching (errno=\(errno, privacy: .public))")
            return
        }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .rename],
            queue: watcherQueue
        )

        source.setEventHandler { [weak self] in
            self?.drainPendingCommands()
        }

        source.setCancelHandler {
            close(fd)
        }

        stateBox.withLock { box in
            box.commandHandler = handler
            box.watchSource = source
        }

        source.resume()

        // Drain any commands written before the watcher was attached.
        watcherQueue.async { [weak self] in
            self?.drainPendingCommands()
        }
    }

    public func stopWatchingCommands() {
        let source = stateBox.withLock { box -> DispatchSourceFileSystemObject? in
            let existing = box.watchSource
            box.watchSource = nil
            box.commandHandler = nil
            return existing
        }
        source?.cancel()
    }

    private func drainPendingCommands() {
        guard let storage else { return }
        let handler = stateBox.withLock { $0.commandHandler }
        guard let handler else { return }

        let commands = storage.drainCommands(maxAge: commandMaxAge)
        for command in commands {
            handler(command)
        }
    }

    private func scheduleTimelineReload(force: Bool) {
        let now = ProcessInfo.processInfo.systemUptime

        enum ReloadAction {
            case none
            case reloadNow(cancel: SendableWorkItem?)
            case scheduleTrailing(delay: TimeInterval, item: SendableWorkItem)
            case alreadyScheduled
        }

        let action = stateBox.withLock { box -> ReloadAction in
            guard !box.isStopped else {
                return .none
            }

            if force || reloadMinInterval <= 0 {
                box.pendingReloadToken &+= 1
                let pending = box.pendingReloadWorkItem
                box.pendingReloadWorkItem = nil
                box.lastReloadUptime = now
                return .reloadNow(cancel: pending)
            }

            if let last = box.lastReloadUptime {
                let elapsed = now - last
                if elapsed >= reloadMinInterval {
                    box.pendingReloadToken &+= 1
                    let pending = box.pendingReloadWorkItem
                    box.pendingReloadWorkItem = nil
                    box.lastReloadUptime = now
                    return .reloadNow(cancel: pending)
                }

                if box.pendingReloadWorkItem != nil {
                    return .alreadyScheduled
                }

                box.pendingReloadToken &+= 1
                let token = box.pendingReloadToken
                let workItem = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    let shouldReload = self.stateBox.withLock { state -> Bool in
                        guard !state.isStopped,
                              state.pendingReloadToken == token,
                              state.pendingReloadWorkItem != nil else {
                            return false
                        }
                        state.pendingReloadWorkItem = nil
                        state.lastReloadUptime = ProcessInfo.processInfo.systemUptime
                        return true
                    }
                    if shouldReload {
                        self.reloader.reloadAllTimelines()
                    }
                }
                let wrappedItem = SendableWorkItem(item: workItem)
                box.pendingReloadWorkItem = wrappedItem
                return .scheduleTrailing(delay: max(0.01, reloadMinInterval - elapsed), item: wrappedItem)
            }

            box.pendingReloadToken &+= 1
            box.lastReloadUptime = now
            return .reloadNow(cancel: nil)
        }

        switch action {
        case .none, .alreadyScheduled:
            break

        case .reloadNow(let pending):
            pending?.cancel()
            reloader.reloadAllTimelines()

        case .scheduleTrailing(let delay, let wrappedItem):
            reloadQueue.asyncAfter(deadline: .now() + delay, execute: wrappedItem.item)
        }
    }
}
