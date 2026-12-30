import AcidScopeProtocol
import AppKit
import CoreAudio
import Foundation
import Synchronization

public enum ProcessTapError: Error, Sendable {
    case processNotFound(String)
    case unsupportedFormat(String)
    case osStatus(String, OSStatus)
}

/// Native macOS Core Audio Process Tap (`CATapDescription`, macOS 14.2+) capturing system-wide
/// output audio (excluding AcidScope itself) or a single application's audio mixdown.
///
/// Guarantees reverse-order destruction of IOProc -> Private Aggregate Device -> Process Tap
/// on `stop()`, `deinit`, and partial-start error rollback so zero HAL devices leak.
public final class ProcessTapSource: SystemAudioCaptureProvider, @unchecked Sendable {
    public static let aggregateUIDPrefix = "com.acidscope.tap.aggregate."

    private struct ListenerBlockBox: @unchecked Sendable {
        let block: AudioObjectPropertyListenerBlock
    }

    private struct CachedPIDMetadata: Sendable {
        let bundleId: String?
        let name: String
        let hasRunningApp: Bool
    }

    private struct TapState: @unchecked Sendable {
        var tapID: AudioObjectID = kAudioObjectUnknown
        var aggregateDeviceID: AudioDeviceID = kAudioObjectUnknown
        var aggregateUID: String?
        var ioProcID: AudioDeviceIOProcID?
        var sampleRate: Double = 48_000.0
        var isRunning: Bool = false
        var sessionGeneration: UInt64 = 0
        var activeDisplayName: String = "System Audio"
        var activeIdentifier: String?
        var activeType: AudioSourceType = .systemTap
        var targetObjectIDs: [AudioObjectID] = []
        var sampleRateListener: ListenerBlockBox?
        var processListListener: ListenerBlockBox?
        var watchdogTimer: DispatchSourceTimer?
    }

    private struct Callbacks: Sendable {
        var onRunningAppsChanged: (@Sendable ([RunningAudioApp]) -> Void)?
        var onPermissionStatusChanged: (@Sendable (AudioPermissionStatus) -> Void)?
        var onTargetProcessExited: (@Sendable (String) -> Void)?
        var onSampleRateChanged: (@Sendable (Double) -> Void)?
    }

    private let ringBuffer: LockFreeAudioRingBuffer
    private let watchdog: SilenceWatchdog
    private let stateBox = Mutex<TapState>(TapState())
    private let callbacksBox = Mutex<Callbacks>(Callbacks())
    private let lifecycleLock = Mutex<Void>(())
    private let listenerQueue = DispatchQueue(label: "com.acidscope.audio.processtap.listener")
    private let disconnectQueue = DispatchQueue(label: "com.acidscope.audio.processtap.disconnect", qos: .userInitiated)

    // Owned exclusively by `listenerQueue`
    private var lastEnumeratedApps: [RunningAudioApp] = []
    private var pidMetadataCache: [pid_t: CachedPIDMetadata] = [:]

    public var onRunningAppsChanged: (@Sendable ([RunningAudioApp]) -> Void)? {
        get { callbacksBox.withLock { $0.onRunningAppsChanged } }
        set { callbacksBox.withLock { $0.onRunningAppsChanged = newValue } }
    }

    public var onPermissionStatusChanged: (@Sendable (AudioPermissionStatus) -> Void)? {
        get { callbacksBox.withLock { $0.onPermissionStatusChanged } }
        set { callbacksBox.withLock { $0.onPermissionStatusChanged = newValue } }
    }

    public var onTargetProcessExited: (@Sendable (String) -> Void)? {
        get { callbacksBox.withLock { $0.onTargetProcessExited } }
        set { callbacksBox.withLock { $0.onTargetProcessExited = newValue } }
    }

    public var onSampleRateChanged: (@Sendable (Double) -> Void)? {
        get { callbacksBox.withLock { $0.onSampleRateChanged } }
        set { callbacksBox.withLock { $0.onSampleRateChanged = newValue } }
    }

    public init(
        ringBuffer: LockFreeAudioRingBuffer,
        watchdog: SilenceWatchdog = SilenceWatchdog()
    ) {
        self.ringBuffer = ringBuffer
        self.watchdog = watchdog
        installProcessListListener()
    }

    deinit {
        removeProcessListListener()
        stopSync()
    }

    public var isAvailable: Bool { true }

    public var permissionStatus: AudioPermissionStatus {
        get async { watchdog.currentStatus }
    }

    public var currentPermissionStatus: AudioPermissionStatus {
        watchdog.currentStatus
    }

    public var activeSampleRate: Double {
        stateBox.withLock { $0.sampleRate }
    }

    public var isRunning: Bool {
        stateBox.withLock { $0.isRunning }
    }

    // MARK: - Running Audio Apps Enumeration

    public func enumerateRunningAudioApps() -> [RunningAudioApp] {
        Self.enumerateRunningAudioApps()
    }

    public func listRunningAudioApps() async -> [RunningAudioApp] {
        Self.enumerateRunningAudioApps()
    }

    public static func enumerateRunningAudioApps() -> [RunningAudioApp] {
        var scratchCache: [pid_t: CachedPIDMetadata] = [:]
        return scanAudioProcesses(pidCache: &scratchCache).apps
    }

    /// Single-pass Core Audio process scan returning both running apps and whether any non-self
    /// process (or any of `targetObjectIDs`) is currently outputting audio.
    private static func scanAudioProcesses(
        targetObjectIDs: [AudioObjectID] = [],
        pidCache: inout [pid_t: CachedPIDMetadata]
    ) -> (apps: [RunningAudioApp], anyOtherOutputting: Bool, anyTargetOutputting: Bool) {
        struct MergedEntry {
            var isOutputting: Bool
            var hasRunningApp: Bool
            var app: RunningAudioApp
        }

        let selfPID = getpid()
        let processObjects = CoreAudioUtilities.allProcessObjectIDs()
        let targetSet = targetObjectIDs.isEmpty ? Set<AudioObjectID>() : Set(targetObjectIDs)

        var merged: [String: MergedEntry] = [:]
        var seenPIDs = Set<pid_t>()
        seenPIDs.reserveCapacity(processObjects.count)
        var anyOtherOutputting = false
        var anyTargetOutputting = false

        for objectID in processObjects where objectID != kAudioObjectUnknown {
            let isOutputting = CoreAudioUtilities.isProcessRunningOutput(objectID)
            if isOutputting && targetSet.contains(objectID) {
                anyTargetOutputting = true
            }

            guard let pid = CoreAudioUtilities.processPID(for: objectID), pid > 0, pid != selfPID else {
                continue
            }
            seenPIDs.insert(pid)
            if isOutputting {
                anyOtherOutputting = true
            }

            let meta: CachedPIDMetadata
            if let cached = pidCache[pid] {
                meta = cached
            } else {
                let runningApp = NSRunningApplication(processIdentifier: pid)
                let bundleId = runningApp?.bundleIdentifier ?? CoreAudioUtilities.processBundleID(for: objectID)
                let name = runningApp?.localizedName ?? bundleId ?? "PID \(pid)"
                let resolved = CachedPIDMetadata(
                    bundleId: bundleId,
                    name: name,
                    hasRunningApp: runningApp != nil
                )
                pidCache[pid] = resolved
                meta = resolved
            }

            let key = meta.bundleId ?? String(pid)
            if var existing = merged[key] {
                existing.isOutputting = existing.isOutputting || isOutputting
                if !existing.hasRunningApp && meta.hasRunningApp {
                    existing.app = RunningAudioApp(pid: pid, bundleId: meta.bundleId, name: meta.name)
                    existing.hasRunningApp = true
                }
                merged[key] = existing
            } else {
                merged[key] = MergedEntry(
                    isOutputting: isOutputting,
                    hasRunningApp: meta.hasRunningApp,
                    app: RunningAudioApp(pid: pid, bundleId: meta.bundleId, name: meta.name)
                )
            }
        }

        // Evict exited PIDs so cache stays bounded and never aliases recycled PIDs.
        if !pidCache.isEmpty {
            pidCache = pidCache.filter { seenPIDs.contains($0.key) }
        }

        let apps = merged.values
            .filter { $0.hasRunningApp || $0.isOutputting }
            .sorted { lhs, rhs in
                if lhs.isOutputting != rhs.isOutputting { return lhs.isOutputting }
                return lhs.app.name.localizedCaseInsensitiveCompare(rhs.app.name) == .orderedAscending
            }
            .map(\.app)

        return (apps, anyOtherOutputting, anyTargetOutputting)
    }

    /// Returns any currently registered private HAL aggregate devices created by AcidScope.
    /// Used to verify zero HAL leaks on switch/stop/quit.
    public static func listAcidScopeAggregateDeviceUIDs() -> [String] {
        var found: [String] = []
        for id in CoreAudioUtilities.allDeviceIDs() where id != kAudioObjectUnknown {
            if let uid = CoreAudioUtilities.stringProperty(id, selector: kAudioDevicePropertyDeviceUID),
               uid.hasPrefix(aggregateUIDPrefix) {
                found.append(uid)
            }
        }
        return found
    }

    /// Returns true if any non-self process is currently outputting audio.
    public static func isAnyOtherProcessOutputting() -> Bool {
        let selfPID = getpid()
        for objectID in CoreAudioUtilities.allProcessObjectIDs() where objectID != kAudioObjectUnknown {
            guard let pid = CoreAudioUtilities.processPID(for: objectID), pid != selfPID else { continue }
            if CoreAudioUtilities.isProcessRunningOutput(objectID) {
                return true
            }
        }
        return false
    }

    // MARK: - SystemAudioCaptureProvider

    public func startSystemTap() async throws {
        try startSystemTapSync()
    }

    public func startAppTap(bundleIdOrPid: String) async throws {
        try startAppTapSync(bundleIdOrPid: bundleIdOrPid)
    }

    public func stop() async {
        stopSync()
    }

    // MARK: - Synchronous Lifecycle API

    public func startSystemTapSync() throws {
        try lifecycleLock.withLock { _ in
            stopLocked()

            var excludeIDs: [AudioObjectID] = []
            if let selfObjID = CoreAudioUtilities.translatePIDToProcessObject(getpid()), selfObjID != kAudioObjectUnknown {
                excludeIDs.append(selfObjID)
            }

            let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: excludeIDs)
            desc.name = "AcidScope System Audio Tap"
            desc.isPrivate = true
            desc.muteBehavior = .unmuted

            try activateTapLocked(
                description: desc,
                type: .systemTap,
                identifier: nil,
                displayName: "System Audio",
                targetObjectIDs: []
            )
        }
    }

    public func startAppTapSync(bundleIdOrPid: String) throws {
        try lifecycleLock.withLock { _ in
            stopLocked()

            guard let target = Self.resolveProcessObjects(matching: bundleIdOrPid) else {
                throw ProcessTapError.processNotFound(bundleIdOrPid)
            }

            let desc = CATapDescription(stereoMixdownOfProcesses: target.objectIDs)
            desc.name = "AcidScope App Tap (\(target.displayName))"
            desc.isPrivate = true
            desc.muteBehavior = .unmuted

            try activateTapLocked(
                description: desc,
                type: .appTap,
                identifier: bundleIdOrPid,
                displayName: target.displayName,
                targetObjectIDs: target.objectIDs
            )
        }
    }

    public func stopSync() {
        lifecycleLock.withLock { _ in
            stopLocked()
        }
    }

    private func stopIfMatching(generation: UInt64) -> Bool {
        lifecycleLock.withLock { _ in
            let matches = stateBox.withLock { $0.isRunning && $0.sessionGeneration == generation }
            guard matches else { return false }
            stopLocked()
            return true
        }
    }

    private func stopLocked() {
        let snapshot = stateBox.withLock { state -> (AudioDeviceID, AudioDeviceIOProcID?, AudioObjectID, ListenerBlockBox?, DispatchSourceTimer?) in
            let aggID = state.aggregateDeviceID
            let proc = state.ioProcID
            let tap = state.tapID
            let srListener = state.sampleRateListener
            let timer = state.watchdogTimer
            state.aggregateDeviceID = kAudioObjectUnknown
            state.aggregateUID = nil
            state.ioProcID = nil
            state.tapID = kAudioObjectUnknown
            state.targetObjectIDs = []
            state.sampleRateListener = nil
            state.watchdogTimer = nil
            state.isRunning = false
            state.sessionGeneration &+= 1
            return (aggID, proc, tap, srListener, timer)
        }

        snapshot.4?.cancel()

        // Strict reverse-order teardown to prevent any HAL leak.
        // Intentionally does NOT reset `watchdog` so real TCC permission status is preserved across switches.
        if snapshot.0 != kAudioObjectUnknown, let srListener = snapshot.3 {
            var srAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyNominalSampleRate,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(snapshot.0, &srAddress, listenerQueue, srListener.block)
        }
        if snapshot.0 != kAudioObjectUnknown, let proc = snapshot.1 {
            AudioDeviceStop(snapshot.0, proc)
            AudioDeviceDestroyIOProcID(snapshot.0, proc)
        }
        if snapshot.0 != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(snapshot.0)
        }
        if snapshot.2 != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(snapshot.2)
        }
    }

    private func activateTapLocked(
        description: CATapDescription,
        type: AudioSourceType,
        identifier: String?,
        displayName: String,
        targetObjectIDs: [AudioObjectID]
    ) throws {
        var tapID: AudioObjectID = kAudioObjectUnknown
        let tapStatus = AudioHardwareCreateProcessTap(description, &tapID)
        guard tapStatus == noErr, tapID != kAudioObjectUnknown else {
            throw ProcessTapError.osStatus("AudioHardwareCreateProcessTap", tapStatus)
        }

        guard let tapUID = CoreAudioUtilities.stringProperty(tapID, selector: kAudioTapPropertyUID) else {
            AudioHardwareDestroyProcessTap(tapID)
            throw ProcessTapError.osStatus("kAudioTapPropertyUID", kAudioHardwareUnspecifiedError)
        }

        let aggregateUID = "\(Self.aggregateUIDPrefix)\(UUID().uuidString)"
        let aggregateDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AcidScope Tap Aggregate",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapUID,
                    kAudioSubTapDriftCompensationKey: true
                ]
            ]
        ]

        var aggregateID: AudioDeviceID = kAudioObjectUnknown
        let aggStatus = AudioHardwareCreateAggregateDevice(aggregateDesc as CFDictionary, &aggregateID)
        guard aggStatus == noErr, aggregateID != kAudioObjectUnknown else {
            AudioHardwareDestroyProcessTap(tapID)
            throw ProcessTapError.osStatus("AudioHardwareCreateAggregateDevice", aggStatus)
        }

        if let asbd = CoreAudioUtilities.inputStreamFormat(for: aggregateID) {
            let isFloat32PCM = asbd.mFormatID == kAudioFormatLinearPCM
                && (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
                && asbd.mBitsPerChannel == 32
            guard isFloat32PCM else {
                AudioHardwareDestroyAggregateDevice(aggregateID)
                AudioHardwareDestroyProcessTap(tapID)
                throw ProcessTapError.unsupportedFormat(
                    "\(displayName) tap uses unsupported stream format (id=\(asbd.mFormatID), bits=\(asbd.mBitsPerChannel), flags=\(asbd.mFormatFlags))"
                )
            }
        }

        let sr = CoreAudioUtilities.nominalSampleRate(for: aggregateID) ?? 48_000.0
        let ring = self.ringBuffer
        let wd = self.watchdog
        wd.reset()

        var ioProcID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, nil) { _, inInputData, _, _, _ in
            let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
            guard let firstValid = abl.first(where: { $0.mData != nil && $0.mNumberChannels > 0 && $0.mDataByteSize > 0 }) else {
                return
            }
            let frameCount = Int(firstValid.mDataByteSize) / (MemoryLayout<Float>.size * Int(firstValid.mNumberChannels))
            let maxAbs = ring.writeAudioBufferList(inInputData, frameCount: frameCount, channelOffset: 0)
            wd.recordBuffer(maxAbsSample: maxAbs)
        }
        guard procStatus == noErr, let createdProc = ioProcID else {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            AudioHardwareDestroyProcessTap(tapID)
            throw ProcessTapError.osStatus("AudioDeviceCreateIOProcIDWithBlock", procStatus)
        }

        let startStatus = AudioDeviceStart(aggregateID, createdProc)
        guard startStatus == noErr else {
            AudioDeviceDestroyIOProcID(aggregateID, createdProc)
            AudioHardwareDestroyAggregateDevice(aggregateID)
            AudioHardwareDestroyProcessTap(tapID)
            throw ProcessTapError.osStatus("AudioDeviceStart", startStatus)
        }

        let srListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, let newRate = CoreAudioUtilities.nominalSampleRate(for: aggregateID) else { return }
            let changed = self.stateBox.withLock { state -> Bool in
                guard state.aggregateDeviceID == aggregateID, state.sampleRate != newRate else { return false }
                state.sampleRate = newRate
                return true
            }
            if changed {
                let callback = self.callbacksBox.withLock { $0.onSampleRateChanged }
                callback?(newRate)
            }
        }
        var srAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let srListenerStatus = AudioObjectAddPropertyListenerBlock(aggregateID, &srAddress, listenerQueue, srListener)
        let installedSRListener: ListenerBlockBox? = (srListenerStatus == noErr) ? ListenerBlockBox(block: srListener) : nil

        let timer = makeWatchdogTimer()

        stateBox.withLock { state in
            state.tapID = tapID
            state.aggregateDeviceID = aggregateID
            state.aggregateUID = aggregateUID
            state.ioProcID = createdProc
            state.sampleRate = sr
            state.isRunning = true
            state.sessionGeneration &+= 1
            state.activeType = type
            state.activeIdentifier = identifier
            state.activeDisplayName = displayName
            state.targetObjectIDs = targetObjectIDs
            state.sampleRateListener = installedSRListener
            state.watchdogTimer = timer
        }

        timer.resume()
    }

    // MARK: - Silence Watchdog Polling (Single-Pass Fused Scan)

    private func makeWatchdogTimer() -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: listenerQueue)
        timer.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(500))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let snapshot = self.stateBox.withLock { state -> (Bool, AudioSourceType, [AudioObjectID]) in
                (state.isRunning, state.activeType, state.targetObjectIDs)
            }
            guard snapshot.0 else { return }

            let scan = Self.scanAudioProcesses(
                targetObjectIDs: snapshot.1 == .appTap ? snapshot.2 : [],
                pidCache: &self.pidMetadataCache
            )

            let previous = self.watchdog.currentStatus
            let outputActive: Bool
            switch snapshot.1 {
            case .systemTap:
                outputActive = scan.anyOtherOutputting
            case .appTap:
                outputActive = scan.anyTargetOutputting
            default:
                outputActive = false
            }
            let updated = self.watchdog.evaluate(systemOutputActive: outputActive)
            if updated != previous {
                let callback = self.callbacksBox.withLock { $0.onPermissionStatusChanged }
                callback?(updated)
            }

            if scan.apps != self.lastEnumeratedApps {
                self.lastEnumeratedApps = scan.apps
                let callback = self.callbacksBox.withLock { $0.onRunningAppsChanged }
                callback?(scan.apps)
            }
        }
        return timer
    }

    // MARK: - Process List Listener

    private func installProcessListListener() {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            let scan = Self.scanAudioProcesses(pidCache: &self.pidMetadataCache)
            if scan.apps != self.lastEnumeratedApps {
                self.lastEnumeratedApps = scan.apps
                let appsCallback = self.callbacksBox.withLock { $0.onRunningAppsChanged }
                appsCallback?(scan.apps)
            }

            let tapCheck = self.stateBox.withLock { state -> ([AudioObjectID], String, UInt64)? in
                guard state.isRunning, state.activeType == .appTap, !state.targetObjectIDs.isEmpty else {
                    return nil
                }
                return (state.targetObjectIDs, state.activeDisplayName, state.sessionGeneration)
            }
            if let (targetIDs, displayName, generation) = tapCheck {
                let liveIDs = Set(CoreAudioUtilities.allProcessObjectIDs())
                let hasLiveTarget = targetIDs.contains { liveIDs.contains($0) }
                if !hasLiveTarget {
                    // Dispatch off `listenerQueue` to prevent AB-BA deadlocks with HAL listener removal.
                    self.disconnectQueue.async { [weak self] in
                        guard let self, self.stopIfMatching(generation: generation) else { return }
                        let exitCallback = self.callbacksBox.withLock { $0.onTargetProcessExited }
                        exitCallback?(displayName)
                    }
                }
            }
        }
        stateBox.withLock { $0.processListListener = ListenerBlockBox(block: block) }
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, listenerQueue, block)
    }

    private func removeProcessListListener() {
        let listener = stateBox.withLock { state -> ListenerBlockBox? in
            let current = state.processListListener
            state.processListListener = nil
            return current
        }
        guard let listener else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, listenerQueue, listener.block)
    }

    // MARK: - Process Resolution

    private static func resolveProcessObjects(matching identifier: String) -> (objectIDs: [AudioObjectID], displayName: String)? {
        if let pidInt = Int32(identifier),
           let objID = CoreAudioUtilities.translatePIDToProcessObject(pidInt) {
            let app = NSRunningApplication(processIdentifier: pidInt)
            // If this PID belongs to a multi-process app bundle, include sibling helper processes too.
            if let bundleId = app?.bundleIdentifier ?? CoreAudioUtilities.processBundleID(for: objID) {
                var siblingIDs: [AudioObjectID] = []
                for candidate in CoreAudioUtilities.allProcessObjectIDs() where candidate != kAudioObjectUnknown {
                    guard let cPID = CoreAudioUtilities.processPID(for: candidate) else { continue }
                    let cBundle = NSRunningApplication(processIdentifier: cPID)?.bundleIdentifier
                        ?? CoreAudioUtilities.processBundleID(for: candidate)
                    if cBundle == bundleId {
                        siblingIDs.append(candidate)
                    }
                }
                if !siblingIDs.isEmpty {
                    let name = app?.localizedName ?? bundleId
                    return (siblingIDs, name)
                }
            }
            let name = app?.localizedName ?? "PID \(pidInt)"
            return ([objID], name)
        }

        let lower = identifier.lowercased()
        var matchedIDs: [AudioObjectID] = []
        var preferredName: String?
        var fallbackName: String?
        for objID in CoreAudioUtilities.allProcessObjectIDs() where objID != kAudioObjectUnknown {
            guard let pid = CoreAudioUtilities.processPID(for: objID) else { continue }
            let app = NSRunningApplication(processIdentifier: pid)
            let bundleId = app?.bundleIdentifier ?? CoreAudioUtilities.processBundleID(for: objID)
            let name = app?.localizedName ?? bundleId ?? "PID \(pid)"
            if bundleId?.lowercased() == lower || name.lowercased() == lower {
                matchedIDs.append(objID)
                if preferredName == nil, let localized = app?.localizedName {
                    preferredName = localized
                }
                if fallbackName == nil {
                    fallbackName = name
                }
            }
        }
        guard !matchedIDs.isEmpty else { return nil }
        return (matchedIDs, preferredName ?? fallbackName ?? identifier)
    }
}
