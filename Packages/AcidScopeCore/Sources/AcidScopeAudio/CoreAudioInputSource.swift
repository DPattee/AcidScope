import AcidScopeProtocol
import CoreAudio
import Foundation
import Synchronization

public enum CoreAudioInputError: Error, Sendable {
    case deviceNotFound(String)
    case unsupportedFormat(String)
    case osStatus(String, OSStatus)
}

/// Captures audio from any Core Audio input device (mic, USB interface, DJ mixer, virtual device)
/// using a real-time HAL IOProc feeding `LockFreeAudioRingBuffer`.
public final class CoreAudioInputSource: @unchecked Sendable {
    private struct ListenerBlockBox: @unchecked Sendable {
        let block: AudioObjectPropertyListenerBlock
    }

    private struct Callbacks: Sendable {
        var onDevicesChanged: (@Sendable ([AudioInputDevice]) -> Void)?
        var onSampleRateChanged: (@Sendable (Double) -> Void)?
        var onActiveDeviceDisconnected: (@Sendable (String) -> Void)?
    }

    private struct CaptureState: @unchecked Sendable {
        var deviceID: AudioDeviceID = kAudioObjectUnknown
        var deviceUID: String?
        var deviceName: String = ""
        var channelCount: Int = 2
        var ioProcID: AudioDeviceIOProcID?
        var sampleRate: Double = 48_000.0
        var isRunning: Bool = false
        var sessionGeneration: UInt64 = 0
        var sampleRateListener: ListenerBlockBox?
        var isAliveListener: ListenerBlockBox?
        var devicesListener: ListenerBlockBox?
    }

    private final class AtomicIntBox: Sendable {
        let value = Atomic<Int>(0)
    }

    private let ringBuffer: LockFreeAudioRingBuffer
    private let stateLock = Mutex<CaptureState>(CaptureState())
    private let lifecycleLock = Mutex<Void>(())
    private let callbacksBox = Mutex<Callbacks>(Callbacks())
    private let channelOffsetBox = AtomicIntBox()
    private let listenerQueue = DispatchQueue(label: "com.acidscope.audio.input.listener")
    private let disconnectQueue = DispatchQueue(label: "com.acidscope.audio.input.disconnect", qos: .userInitiated)

    public var onDevicesChanged: (@Sendable ([AudioInputDevice]) -> Void)? {
        get { callbacksBox.withLock { $0.onDevicesChanged } }
        set { callbacksBox.withLock { $0.onDevicesChanged = newValue } }
    }

    public var onSampleRateChanged: (@Sendable (Double) -> Void)? {
        get { callbacksBox.withLock { $0.onSampleRateChanged } }
        set { callbacksBox.withLock { $0.onSampleRateChanged = newValue } }
    }

    public var onActiveDeviceDisconnected: (@Sendable (String) -> Void)? {
        get { callbacksBox.withLock { $0.onActiveDeviceDisconnected } }
        set { callbacksBox.withLock { $0.onActiveDeviceDisconnected = newValue } }
    }

    public init(ringBuffer: LockFreeAudioRingBuffer) {
        self.ringBuffer = ringBuffer
        installHotPlugListener()
    }

    deinit {
        removeHotPlugListener()
        stop()
    }

    public var isRunning: Bool {
        stateLock.withLock { $0.isRunning }
    }

    public var activeSampleRate: Double {
        stateLock.withLock { $0.sampleRate }
    }

    public var activeDeviceUID: String? {
        stateLock.withLock { $0.deviceUID }
    }

    public var activeDeviceName: String {
        stateLock.withLock { $0.deviceName }
    }

    public var activeChannelCount: Int {
        stateLock.withLock { $0.channelCount }
    }

    /// Updates the stereo channel pair offset live on the real-time IOProc without restarting HAL.
    public func setChannelOffset(_ offset: Int) {
        channelOffsetBox.value.store(max(0, offset), ordering: .releasing)
    }

    // MARK: - Device Enumeration

    public static func enumerateInputDevices() -> [AudioInputDevice] {
        let deviceIDs = CoreAudioUtilities.allDeviceIDs()
        guard !deviceIDs.isEmpty else { return [] }

        let defaultInputID = defaultInputDeviceID()
        var results: [AudioInputDevice] = []
        results.reserveCapacity(deviceIDs.count)

        for id in deviceIDs where id != kAudioObjectUnknown {
            let channels = CoreAudioUtilities.inputChannelCount(for: id)
            guard channels > 0 else { continue }
            guard let uid = CoreAudioUtilities.stringProperty(id, selector: kAudioDevicePropertyDeviceUID),
                  !uid.hasPrefix(ProcessTapSource.aggregateUIDPrefix) else {
                continue
            }
            let name = CoreAudioUtilities.stringProperty(id, selector: kAudioObjectPropertyName) ?? uid
            let sampleRate = CoreAudioUtilities.nominalSampleRate(for: id) ?? 48_000.0
            results.append(
                AudioInputDevice(
                    uid: uid,
                    name: name,
                    channelCount: channels,
                    sampleRate: sampleRate,
                    isDefault: id == defaultInputID
                )
            )
        }

        return results.sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    public static func defaultInputDeviceID() -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID: AudioDeviceID = kAudioObjectUnknown
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID) == noErr else {
            return kAudioObjectUnknown
        }
        return deviceID
    }

    // MARK: - Capture Lifecycle

    public func start(deviceUID: String?, channelOffset: Int = 0) throws {
        try lifecycleLock.withLock { _ in
            stopLocked()

            let resolvedID: AudioDeviceID
            if let deviceUID, !deviceUID.isEmpty {
                resolvedID = try Self.deviceID(forUID: deviceUID)
            } else {
                let defID = Self.defaultInputDeviceID()
                guard defID != kAudioObjectUnknown else {
                    throw CoreAudioInputError.deviceNotFound("default")
                }
                resolvedID = defID
            }

            let sr = CoreAudioUtilities.nominalSampleRate(for: resolvedID) ?? 48_000.0
            let uid = CoreAudioUtilities.stringProperty(resolvedID, selector: kAudioDevicePropertyDeviceUID)
            let deviceName = CoreAudioUtilities.stringProperty(resolvedID, selector: kAudioObjectPropertyName) ?? uid ?? "Audio Input"
            let channels = max(1, CoreAudioUtilities.inputChannelCount(for: resolvedID))

            if let asbd = CoreAudioUtilities.inputStreamFormat(for: resolvedID) {
                let isFloat32PCM = asbd.mFormatID == kAudioFormatLinearPCM
                    && (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
                    && asbd.mBitsPerChannel == 32
                guard isFloat32PCM else {
                    throw CoreAudioInputError.unsupportedFormat(
                        "\(deviceName) uses unsupported stream format (id=\(asbd.mFormatID), bits=\(asbd.mBitsPerChannel), flags=\(asbd.mFormatFlags))"
                    )
                }
            }

            channelOffsetBox.value.store(max(0, channelOffset), ordering: .releasing)
            let ring = self.ringBuffer
            let offsetBox = self.channelOffsetBox

            var ioProcID: AudioDeviceIOProcID?
            let createStatus = AudioDeviceCreateIOProcIDWithBlock(&ioProcID, resolvedID, nil) { _, inInputData, _, _, _ in
                let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
                guard let firstValid = abl.first(where: { $0.mData != nil && $0.mNumberChannels > 0 && $0.mDataByteSize > 0 }) else {
                    return
                }
                let frameCount = Int(firstValid.mDataByteSize) / (MemoryLayout<Float>.size * Int(firstValid.mNumberChannels))
                let offset = offsetBox.value.load(ordering: .acquiring)
                ring.writeAudioBufferList(inInputData, frameCount: frameCount, channelOffset: offset)
            }
            guard createStatus == noErr, let createdProc = ioProcID else {
                throw CoreAudioInputError.osStatus("AudioDeviceCreateIOProcIDWithBlock", createStatus)
            }

            let startStatus = AudioDeviceStart(resolvedID, createdProc)
            guard startStatus == noErr else {
                AudioDeviceDestroyIOProcID(resolvedID, createdProc)
                throw CoreAudioInputError.osStatus("AudioDeviceStart", startStatus)
            }

            let srListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                guard let self, let newRate = CoreAudioUtilities.nominalSampleRate(for: resolvedID) else { return }
                let changed = self.stateLock.withLock { state -> Bool in
                    guard state.deviceID == resolvedID, state.sampleRate != newRate else { return false }
                    state.sampleRate = newRate
                    return true
                }
                if changed {
                    let cb = self.callbacksBox.withLock { $0.onSampleRateChanged }
                    cb?(newRate)
                }
            }
            var srAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyNominalSampleRate,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            let srStatus = AudioObjectAddPropertyListenerBlock(resolvedID, &srAddress, listenerQueue, srListener)
            let installedSRListener: ListenerBlockBox? = (srStatus == noErr) ? ListenerBlockBox(block: srListener) : nil

            let nextGeneration = stateLock.withLock { $0.sessionGeneration &+ 1 }

            let aliveListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                guard let self else { return }
                guard !CoreAudioUtilities.isDeviceAlive(resolvedID) else { return }
                let disconnectedName = self.stateLock.withLock { state -> String? in
                    guard state.deviceID == resolvedID,
                          state.isRunning,
                          state.sessionGeneration == nextGeneration else { return nil }
                    return state.deviceName
                }
                if let disconnectedName {
                    // Dispatch off `listenerQueue` to prevent AB-BA deadlocks with HAL listener removal.
                    self.disconnectQueue.async { [weak self] in
                        guard let self, self.stopIfMatching(generation: nextGeneration) else { return }
                        let cb = self.callbacksBox.withLock { $0.onActiveDeviceDisconnected }
                        cb?(disconnectedName)
                    }
                }
            }
            var aliveAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsAlive,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            let aliveStatus = AudioObjectAddPropertyListenerBlock(resolvedID, &aliveAddress, listenerQueue, aliveListener)
            let installedAliveListener: ListenerBlockBox? = (aliveStatus == noErr) ? ListenerBlockBox(block: aliveListener) : nil

            stateLock.withLock { state in
                state.deviceID = resolvedID
                state.deviceUID = uid
                state.deviceName = deviceName
                state.channelCount = channels
                state.ioProcID = createdProc
                state.sampleRate = sr
                state.isRunning = true
                state.sessionGeneration = nextGeneration
                state.sampleRateListener = installedSRListener
                state.isAliveListener = installedAliveListener
            }
        }
    }

    public func stop() {
        lifecycleLock.withLock { _ in
            stopLocked()
        }
    }

    private func stopIfMatching(generation: UInt64) -> Bool {
        lifecycleLock.withLock { _ in
            let matches = stateLock.withLock { $0.isRunning && $0.sessionGeneration == generation }
            guard matches else { return false }
            stopLocked()
            return true
        }
    }

    private func stopLocked() {
        let snapshot = stateLock.withLock { state -> (AudioDeviceID, AudioDeviceIOProcID?, ListenerBlockBox?, ListenerBlockBox?) in
            let id = state.deviceID
            let proc = state.ioProcID
            let srListener = state.sampleRateListener
            let aliveListener = state.isAliveListener
            state.deviceID = kAudioObjectUnknown
            state.deviceUID = nil
            state.deviceName = ""
            state.channelCount = 2
            state.ioProcID = nil
            state.isRunning = false
            state.sessionGeneration &+= 1
            state.sampleRateListener = nil
            state.isAliveListener = nil
            return (id, proc, srListener, aliveListener)
        }

        if snapshot.0 != kAudioObjectUnknown, let srListener = snapshot.2 {
            var srAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyNominalSampleRate,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(snapshot.0, &srAddress, listenerQueue, srListener.block)
        }
        if snapshot.0 != kAudioObjectUnknown, let aliveListener = snapshot.3 {
            var aliveAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsAlive,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(snapshot.0, &aliveAddress, listenerQueue, aliveListener.block)
        }
        if snapshot.0 != kAudioObjectUnknown, let proc = snapshot.1 {
            AudioDeviceStop(snapshot.0, proc)
            AudioDeviceDestroyIOProcID(snapshot.0, proc)
        }
    }

    // MARK: - Hot-Plug Listener

    private func installHotPlugListener() {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            let devices = Self.enumerateInputDevices()
            let devicesCallback = self.callbacksBox.withLock { $0.onDevicesChanged }
            devicesCallback?(devices)

            let activeCheck = self.stateLock.withLock { state -> (String, String, UInt64)? in
                guard state.isRunning, let uid = state.deviceUID else { return nil }
                return (uid, state.deviceName, state.sessionGeneration)
            }
            if let (uid, deviceName, generation) = activeCheck,
               !devices.contains(where: { $0.uid == uid }) {
                self.disconnectQueue.async { [weak self] in
                    guard let self, self.stopIfMatching(generation: generation) else { return }
                    let disconnectCallback = self.callbacksBox.withLock { $0.onActiveDeviceDisconnected }
                    disconnectCallback?(deviceName)
                }
            }
        }
        stateLock.withLock { $0.devicesListener = ListenerBlockBox(block: block) }
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, listenerQueue, block)
    }

    private func removeHotPlugListener() {
        let listener = stateLock.withLock { state -> ListenerBlockBox? in
            let current = state.devicesListener
            state.devicesListener = nil
            return current
        }
        guard let listener else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, listenerQueue, listener.block)
    }

    // MARK: - Device Translation

    private static func deviceID(forUID uid: String) throws -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfUID: CFString = uid as CFString
        var deviceID: AudioDeviceID = kAudioObjectUnknown
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafeMutablePointer(to: &cfUID) { ptr in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                UInt32(MemoryLayout<CFString>.size),
                ptr,
                &size,
                &deviceID
            )
        }
        guard status == noErr, deviceID != kAudioObjectUnknown else {
            throw CoreAudioInputError.deviceNotFound(uid)
        }
        return deviceID
    }
}
