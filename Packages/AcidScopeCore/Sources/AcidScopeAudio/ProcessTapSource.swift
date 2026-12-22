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

    private struct TapState: @unchecked Sendable {
        var tapID: AudioObjectID = kAudioObjectUnknown
        var aggregateDeviceID: AudioDeviceID = kAudioObjectUnknown
        var aggregateUID: String?
        var ioProcID: AudioDeviceIOProcID?
        var sampleRate: Double = 48_000.0
        var isRunning: Bool = false
        var activeDisplayName: String = "System Audio"
        var activeIdentifier: String?
        var activeType: AudioSourceType = .systemTap
        var targetObjectIDs: [AudioObjectID] = []
        var sampleRateListener: ListenerBlockBox?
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
    private var processListListener: AudioObjectPropertyListenerBlock?
    private var watchdogTimer: DispatchSourceTimer?
    private var lastEnumeratedApps: [RunningAudioApp] = []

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

    public var isAvailable: Bool {
        true
    }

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
        struct MergedEntry {
            var isOutputting: Bool
            var hasRunningApp: Bool
            var app: RunningAudioApp
        }

        let selfPID = getpid()
        let processObjects = allProcessObjectIDs()
        var merged: [String: MergedEntry] = [:]

        for objectID in processObjects where objectID != kAudioObjectUnknown {
            guard let pid = processPID(for: objectID), pid > 0, pid != selfPID else { continue }
            let isOutputting = isProcessRunningOutput(objectID)
            let runningApp = NSRunningApplication(processIdentifier: pid)
            let bundleId = runningApp?.bundleIdentifier ?? processBundleID(for: objectID)
            let name = runningApp?.localizedName
                ?? bundleId
                ?? "PID \(pid)"
            let hasRunningApp = runningApp != nil
            let key = bundleId ?? String(pid)

            if var existing = merged[key] {
                existing.isOutputting = existing.isOutputting || isOutputting
                if !existing.hasRunningApp && hasRunningApp {
                    existing.app = RunningAudioApp(pid: pid, bundleId: bundleId, name: name)
                    existing.hasRunningApp = true
                }
                merged[key] = existing
            } else {
                merged[key] = MergedEntry(
                    isOutputting: isOutputting,
                    hasRunningApp: hasRunningApp,
                    app: RunningAudioApp(pid: pid, bundleId: bundleId, name: name)
                )
            }
        }

        return merged.values
            .filter { $0.hasRunningApp || $0.isOutputting }
            .sorted { lhs, rhs in
                if lhs.isOutputting != rhs.isOutputting { return lhs.isOutputting }
                return lhs.app.name.localizedCaseInsensitiveCompare(rhs.app.name) == .orderedAscending
            }
            .map(\.app)
    }

    /// Returns any currently registered private HAL aggregate devices created by AcidScope.
    /// Used to verify zero HAL leaks on switch/stop/quit.
    public static func listAcidScopeAggregateDeviceUIDs() -> [String] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: kAudioObjectUnknown, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else {
            return []
        }
        var found: [String] = []
        for id in ids where id != kAudioObjectUnknown {
            if let uid = stringProperty(id, selector: kAudioDevicePropertyDeviceUID),
               uid.hasPrefix(aggregateUIDPrefix) {
                found.append(uid)
            }
        }
        return found
    }

    /// Returns true if any non-self process is currently outputting audio.
    public static func isAnyOtherProcessOutputting() -> Bool {
        let selfPID = getpid()
        for objectID in allProcessObjectIDs() where objectID != kAudioObjectUnknown {
            guard let pid = processPID(for: objectID), pid != selfPID else { continue }
            if isProcessRunningOutput(objectID) {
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
            if let selfObjID = Self.translatePIDToProcessObject(getpid()), selfObjID != kAudioObjectUnknown {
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

    private func stopLocked() {
        stopWatchdogTimerLocked()

        let snapshot = stateBox.withLock { state -> (AudioDeviceID, AudioDeviceIOProcID?, AudioObjectID, ListenerBlockBox?) in
            let aggID = state.aggregateDeviceID
            let proc = state.ioProcID
            let tap = state.tapID
            let srListener = state.sampleRateListener
            state.aggregateDeviceID = kAudioObjectUnknown
            state.aggregateUID = nil
            state.ioProcID = nil
            state.tapID = kAudioObjectUnknown
            state.targetObjectIDs = []
            state.sampleRateListener = nil
            state.isRunning = false
            return (aggID, proc, tap, srListener)
        }

        // Strict reverse-order teardown to prevent any HAL leak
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

        guard let tapUID = Self.stringProperty(tapID, selector: kAudioTapPropertyUID) else {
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

        if let asbd = Self.inputStreamFormat(for: aggregateID) {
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

        let sr = Self.nominalSampleRate(for: aggregateID) ?? 48_000.0
        let ring = self.ringBuffer
        let wd = self.watchdog
        wd.reset()

        var ioProcID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, nil) { _, inInputData, _, _, _ in
            let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
            guard let firstValid = abl.first(where: { $0.mNumberChannels > 0 && $0.mDataByteSize > 0 }) else { return }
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
            guard let self, let newRate = Self.nominalSampleRate(for: aggregateID) else { return }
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

        stateBox.withLock { state in
            state.tapID = tapID
            state.aggregateDeviceID = aggregateID
            state.aggregateUID = aggregateUID
            state.ioProcID = createdProc
            state.sampleRate = sr
            state.isRunning = true
            state.activeType = type
            state.activeIdentifier = identifier
            state.activeDisplayName = displayName
            state.targetObjectIDs = targetObjectIDs
            state.sampleRateListener = installedSRListener
        }

        startWatchdogTimerLocked()
    }

    // MARK: - Silence Watchdog Polling

    private func startWatchdogTimerLocked() {
        stopWatchdogTimerLocked()
        let timer = DispatchSource.makeTimerSource(queue: listenerQueue)
        timer.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(500))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let snapshot = self.stateBox.withLock { state -> (Bool, AudioSourceType, [AudioObjectID]) in
                (state.isRunning, state.activeType, state.targetObjectIDs)
            }
            guard snapshot.0 else { return }
            let previous = self.watchdog.currentStatus
            let outputActive: Bool
            switch snapshot.1 {
            case .systemTap:
                outputActive = Self.isAnyOtherProcessOutputting()
            case .appTap:
                outputActive = snapshot.2.contains(where: Self.isProcessRunningOutput)
            default:
                outputActive = false
            }
            let updated = self.watchdog.evaluate(systemOutputActive: outputActive)
            if updated != previous {
                let callback = self.callbacksBox.withLock { $0.onPermissionStatusChanged }
                callback?(updated)
            }

            let latestApps = Self.enumerateRunningAudioApps()
            if latestApps != self.lastEnumeratedApps {
                self.lastEnumeratedApps = latestApps
                let callback = self.callbacksBox.withLock { $0.onRunningAppsChanged }
                callback?(latestApps)
            }
        }
        self.watchdogTimer = timer
        timer.resume()
    }

    private func stopWatchdogTimerLocked() {
        watchdogTimer?.cancel()
        watchdogTimer = nil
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
            let apps = Self.enumerateRunningAudioApps()
            self.lastEnumeratedApps = apps
            let appsCallback = self.callbacksBox.withLock { $0.onRunningAppsChanged }
            appsCallback?(apps)

            let tapCheck = self.stateBox.withLock { state -> ([AudioObjectID], String)? in
                guard state.isRunning, state.activeType == .appTap, !state.targetObjectIDs.isEmpty else {
                    return nil
                }
                return (state.targetObjectIDs, state.activeDisplayName)
            }
            if let (targetIDs, displayName) = tapCheck {
                let liveIDs = Set(Self.allProcessObjectIDs())
                let hasLiveTarget = targetIDs.contains { liveIDs.contains($0) }
                if !hasLiveTarget {
                    self.stopSync()
                    let exitCallback = self.callbacksBox.withLock { $0.onTargetProcessExited }
                    exitCallback?(displayName)
                }
            }
        }
        self.processListListener = block
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, listenerQueue, block)
    }

    private func removeProcessListListener() {
        guard let block = processListListener else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, listenerQueue, block)
        processListListener = nil
    }

    // MARK: - Core Audio Process Helpers

    private static func allProcessObjectIDs() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var ids = [AudioObjectID](repeating: kAudioObjectUnknown, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else {
            return []
        }
        return ids
    }

    private static func translatePIDToProcessObject(_ pid: pid_t) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var mutablePID = pid
        var objectID: AudioObjectID = kAudioObjectUnknown
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            UInt32(MemoryLayout<pid_t>.size),
            &mutablePID,
            &size,
            &objectID
        )
        guard status == noErr, objectID != kAudioObjectUnknown else { return nil }
        return objectID
    }

    private static func resolveProcessObjects(matching identifier: String) -> (objectIDs: [AudioObjectID], displayName: String)? {
        if let pidInt = Int32(identifier),
           let objID = translatePIDToProcessObject(pidInt) {
            let name = NSRunningApplication(processIdentifier: pidInt)?.localizedName ?? "PID \(pidInt)"
            return ([objID], name)
        }
        let lower = identifier.lowercased()
        var matchedIDs: [AudioObjectID] = []
        var preferredName: String?
        var fallbackName: String?
        for objID in allProcessObjectIDs() where objID != kAudioObjectUnknown {
            guard let pid = processPID(for: objID) else { continue }
            let app = NSRunningApplication(processIdentifier: pid)
            let bundleId = app?.bundleIdentifier ?? processBundleID(for: objID)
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

    private static func processPID(for objectID: AudioObjectID) -> pid_t? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &pid) == noErr else { return nil }
        return pid
    }

    private static func processBundleID(for objectID: AudioObjectID) -> String? {
        stringProperty(objectID, selector: kAudioProcessPropertyBundleID)
    }

    private static func isProcessRunningOutput(_ objectID: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningOutput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &running) == noErr else { return false }
        return running != 0
    }

    private static func inputStreamFormat(for deviceID: AudioDeviceID) -> AudioStreamBasicDescription? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamFormat,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &asbd) == noErr else {
            return nil
        }
        return asbd
    }

    private static func nominalSampleRate(for deviceID: AudioDeviceID) -> Double? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &rate) == noErr, rate > 0 else {
            return nil
        }
        return rate
    }

    private static func stringProperty(_ objectID: AudioObjectID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &cfStr)
        guard status == noErr, let cfStr else { return nil }
        return cfStr.takeRetainedValue() as String
    }
}
