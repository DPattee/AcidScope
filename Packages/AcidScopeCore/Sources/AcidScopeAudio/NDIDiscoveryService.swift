import AcidScopeProtocol
import CNDIBridge
import Foundation
import Synchronization

/// Background NDI LAN discovery service polling `NDIlib_find_*` via `CNDIBridge`.
/// Deduplicates and sorts discovered sources lexicographically and invokes `onSourcesChanged` only on diffs.
public final class NDIDiscoveryService: @unchecked Sendable {
    private struct RunHandle: @unchecked Sendable {
        let thread: Thread
        let exitSemaphore: DispatchSemaphore
    }

    private struct State: @unchecked Sendable {
        var runHandle: RunHandle?
        var isRunning: Bool = false
        var ndiInitialized: Bool = false
        var groups: String?
        var extraIPs: String?
        var sources: [NDISourceDescriptor] = []
        var onSourcesChanged: (@Sendable ([NDISourceDescriptor]) -> Void)?
    }

    private let stateBox = Mutex<State>(State())
    private let lifecycleLock = Mutex<Void>(())
    private let stopRequestedAtomic = Atomic<Bool>(false)
    private let refreshRequestedAtomic = Atomic<Bool>(false)

    public var discoveredSources: [NDISourceDescriptor] {
        stateBox.withLock { $0.sources }
    }

    public var isRunning: Bool {
        stateBox.withLock { $0.isRunning }
    }

    public var onSourcesChanged: (@Sendable ([NDISourceDescriptor]) -> Void)? {
        get { stateBox.withLock { $0.onSourcesChanged } }
        set { stateBox.withLock { $0.onSourcesChanged = newValue } }
    }

    public init(groups: String? = nil, extraIPs: String? = nil) {
        stateBox.withLock {
            $0.groups = groups
            $0.extraIPs = extraIPs
        }
    }

    deinit {
        stop()
    }

    public func start() {
        lifecycleLock.withLock { _ in
            startLocked()
        }
    }

    public func stop() {
        lifecycleLock.withLock { _ in
            stopLocked()
        }
    }

    public func refreshNow() {
        refreshRequestedAtomic.store(true, ordering: .releasing)
    }

    public func updateConfiguration(groups: String?, extraIPs: String?) {
        lifecycleLock.withLock { _ in
            let needsRestart = stateBox.withLock { state -> Bool in
                let changed = state.groups != groups || state.extraIPs != extraIPs
                state.groups = groups
                state.extraIPs = extraIPs
                return changed && state.isRunning
            }
            if needsRestart {
                stopLocked()
                startLocked()
            }
        }
    }

    private func startLocked() {
        let alreadyRunning = stateBox.withLock { state -> Bool in
            if state.isRunning { return true }
            state.isRunning = true
            return false
        }
        guard !alreadyRunning else { return }

        guard acidscope_ndi_initialize() else {
            stateBox.withLock { $0.isRunning = false }
            return
        }

        stopRequestedAtomic.store(false, ordering: .releasing)
        refreshRequestedAtomic.store(true, ordering: .releasing)

        let exitSem = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            // Unconditionally signal so `stop()`/`deinit` never deadlocks if `self` deallocates before thread entry.
            defer { exitSem.signal() }
            self?.discoveryLoop()
        }
        thread.name = "com.acidscope.ndi.discovery"
        thread.qualityOfService = .utility

        stateBox.withLock { state in
            state.ndiInitialized = true
            state.runHandle = RunHandle(thread: thread, exitSemaphore: exitSem)
        }
        thread.start()
    }

    private func stopLocked() {
        let snapshot = stateBox.withLock { state -> (RunHandle?, Bool) in
            let handle = state.runHandle
            let wasInit = state.ndiInitialized
            state.runHandle = nil
            state.isRunning = false
            state.ndiInitialized = false
            return (handle, wasInit)
        }
        if let handle = snapshot.0 {
            stopRequestedAtomic.store(true, ordering: .releasing)
            handle.exitSemaphore.wait()
            stopRequestedAtomic.store(false, ordering: .releasing)
        }
        if snapshot.1 {
            acidscope_ndi_destroy()
        }
    }

    private func discoveryLoop() {
        let config = stateBox.withLock { (groups: $0.groups, extraIPs: $0.extraIPs) }
        let finder: acidscope_ndi_finder_t? = config.groups.withOptionalCString { groupsPtr in
            config.extraIPs.withOptionalCString { extraIPsPtr in
                acidscope_ndi_finder_create(true, groupsPtr, extraIPsPtr)
            }
        }
        guard let finder else {
            // Mark not-running and balance refcount so future `start()` calls can retry cleanly.
            let shouldDestroy = stateBox.withLock { state -> Bool in
                state.isRunning = false
                state.runHandle = nil
                let wasInit = state.ndiInitialized
                state.ndiInitialized = false
                return wasInit
            }
            if shouldDestroy {
                acidscope_ndi_destroy()
            }
            return
        }
        defer { acidscope_ndi_finder_destroy(finder) }

        var lastPollNanos: UInt64 = 0
        let maxPollIntervalNanos: UInt64 = 2_000_000_000

        while !stopRequestedAtomic.load(ordering: .acquiring) {
            let changed = acidscope_ndi_finder_wait(finder, 500)
            if stopRequestedAtomic.load(ordering: .acquiring) {
                break
            }

            let now = DispatchTime.now().uptimeNanoseconds
            let forcedRefresh = refreshRequestedAtomic.exchange(false, ordering: .acquiring)

            if changed || forcedRefresh || lastPollNanos == 0 || (now &- lastPollNanos) >= maxPollIntervalNanos {
                lastPollNanos = now
                let snapshot = Self.readSources(from: finder)
                let callbackToFire = stateBox.withLock { state -> ((@Sendable ([NDISourceDescriptor]) -> Void), [NDISourceDescriptor])? in
                    guard state.sources != snapshot else { return nil }
                    state.sources = snapshot
                    guard let cb = state.onSourcesChanged else { return nil }
                    return (cb, snapshot)
                }
                if let (callback, list) = callbackToFire {
                    callback(list)
                }
            }
        }
    }

    private static func readSources(from finder: acidscope_ndi_finder_t) -> [NDISourceDescriptor] {
        var count: UInt32 = 0
        guard let ptr = acidscope_ndi_finder_get_sources(finder, &count), count > 0 else {
            return []
        }
        var byName: [String: NDISourceDescriptor] = [:]
        byName.reserveCapacity(Int(count))
        for i in 0..<Int(count) {
            let raw = ptr[i]
            guard let namePtr = raw.name else { continue }
            let name = String(cString: namePtr)
            guard !name.isEmpty else { continue }
            let url = raw.url_address.map { String(cString: $0) }
            byName[name] = NDISourceDescriptor(name: name, urlAddress: url)
        }
        return byName.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

private extension Optional where Wrapped == String {
    func withOptionalCString<R>(_ body: (UnsafePointer<CChar>?) -> R) -> R {
        switch self {
        case .some(let value) where !value.isEmpty:
            return value.withCString { body($0) }
        default:
            return body(nil)
        }
    }
}
