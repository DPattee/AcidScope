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

    private let ringBuffer: LockFreeAudioRingBuffer
    private let stateLock = Mutex<CaptureState>(CaptureState())
    private let lifecycleLock = Mutex<Void>(())
    private let callbacksBox = Mutex<Callbacks>(Callbacks())
    private let listenerQueue = DispatchQueue(label: "com.acidscope.audio.input.listener")
    private var devicesListenerBlock: AudioObjectPropertyListenerBlock?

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

    private struct CaptureState: @unchecked Sendable {
        var deviceID: AudioDeviceID = kAudioObjectUnknown
        var deviceUID: String?
        var deviceName: String = ""
        var ioProcID: AudioDeviceIOProcID?
        var sampleRate: Double = 48_000.0
        var channelOffset: Int = 0
        var isRunning: Bool = false
        var sampleRateListener: ListenerBlockBox?
        var isAliveListener: ListenerBlockBox?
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

    // MARK: - Device Enumeration

    public static func enumerateInputDevices() -> [AudioInputDevice] {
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
        var deviceIDs = [AudioDeviceID](repeating: kAudioObjectUnknown, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceIDs) == noErr else {
            return []
        }

        let defaultInputID = defaultInputDeviceID()
        var results: [AudioInputDevice] = []
        for id in deviceIDs where id != kAudioObjectUnknown {
            let channels = inputChannelCount(for: id)
            guard channels > 0 else { continue }
            guard let uid = stringProperty(id, selector: kAudioDevicePropertyDeviceUID),
                  !uid.hasPrefix("com.acidscope.tap.aggregate.") else {
                continue
            }
            let name = stringProperty(id, selector: kAudioObjectPropertyName) ?? uid
            let sampleRate = nominalSampleRate(for: id) ?? 48_000.0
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

            let sr = Self.nominalSampleRate(for: resolvedID) ?? 48_000.0
            let uid = Self.stringProperty(resolvedID, selector: kAudioDevicePropertyDeviceUID)
            let deviceName = Self.stringProperty(resolvedID, selector: kAudioObjectPropertyName) ?? uid ?? "Audio Input"
            if let asbd = Self.inputStreamFormat(for: resolvedID) {
                let isFloat32PCM = asbd.mFormatID == kAudioFormatLinearPCM
                    && (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
                    && asbd.mBitsPerChannel == 32
                guard isFloat32PCM else {
                    throw CoreAudioInputError.unsupportedFormat(
                        "\(deviceName) uses unsupported stream format (id=\(asbd.mFormatID), bits=\(asbd.mBitsPerChannel), flags=\(asbd.mFormatFlags))"
                    )
                }
            }
            let ring = self.ringBuffer
            let offset = max(0, channelOffset)

            var ioProcID: AudioDeviceIOProcID?
            let createStatus = AudioDeviceCreateIOProcIDWithBlock(&ioProcID, resolvedID, nil) { _, inInputData, _, _, _ in
                let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
                guard let firstValid = abl.first(where: { $0.mNumberChannels > 0 && $0.mDataByteSize > 0 }) else { return }
                let frameCount = Int(firstValid.mDataByteSize) / (MemoryLayout<Float>.size * Int(firstValid.mNumberChannels))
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
                guard let self, let newRate = Self.nominalSampleRate(for: resolvedID) else { return }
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

            let aliveListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                guard let self else { return }
                guard !Self.isDeviceAlive(resolvedID) else { return }
                let disconnectedName = self.stateLock.withLock { state -> String? in
                    guard state.deviceID == resolvedID, state.isRunning else { return nil }
                    return state.deviceName
                }
                if let disconnectedName {
                    self.stop()
                    let cb = self.callbacksBox.withLock { $0.onActiveDeviceDisconnected }
                    cb?(disconnectedName)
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
                state.ioProcID = createdProc
                state.sampleRate = sr
                state.channelOffset = offset
                state.isRunning = true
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

    private func stopLocked() {
        let snapshot = stateLock.withLock { state -> (AudioDeviceID, AudioDeviceIOProcID?, ListenerBlockBox?, ListenerBlockBox?) in
            let id = state.deviceID
            let proc = state.ioProcID
            let srListener = state.sampleRateListener
            let aliveListener = state.isAliveListener
            state.deviceID = kAudioObjectUnknown
            state.deviceUID = nil
            state.deviceName = ""
            state.ioProcID = nil
            state.isRunning = false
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

            let activeCheck = self.stateLock.withLock { state -> (String, String)? in
                guard state.isRunning, let uid = state.deviceUID else { return nil }
                return (uid, state.deviceName)
            }
            if let (uid, deviceName) = activeCheck,
               !devices.contains(where: { $0.uid == uid }) {
                self.stop()
                let disconnectCallback = self.callbacksBox.withLock { $0.onActiveDeviceDisconnected }
                disconnectCallback?(deviceName)
            }
        }
        self.devicesListenerBlock = block
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, listenerQueue, block)
    }

    private func removeHotPlugListener() {
        guard let block = devicesListenerBlock else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, listenerQueue, block)
        devicesListenerBlock = nil
    }

    // MARK: - Property Helpers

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
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<CFString>.size), ptr, &size, &deviceID)
        }
        guard status == noErr, deviceID != kAudioObjectUnknown else {
            throw CoreAudioInputError.deviceNotFound(uid)
        }
        return deviceID
    }

    private static func inputChannelCount(for deviceID: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else {
            return 0
        }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, raw) == noErr else {
            return 0
        }
        let abl = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return abl.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func isDeviceAlive(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var alive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &alive) == noErr else {
            return false
        }
        return alive != 0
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
