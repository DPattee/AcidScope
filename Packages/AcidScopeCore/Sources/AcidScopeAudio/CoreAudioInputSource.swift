import AcidScopeProtocol
import CoreAudio
import Foundation
import Synchronization

public enum CoreAudioInputError: Error, Sendable {
    case deviceNotFound(String)
    case osStatus(String, OSStatus)
}

/// Captures audio from any Core Audio input device (mic, USB interface, DJ mixer, virtual device)
/// using a real-time HAL IOProc feeding `LockFreeAudioRingBuffer`.
public final class CoreAudioInputSource: @unchecked Sendable {
    private let ringBuffer: LockFreeAudioRingBuffer
    private let stateLock = Mutex<CaptureState>(CaptureState())
    private let lifecycleLock = Mutex<Void>(())
    private let onDevicesChangedBox = Mutex<(@Sendable ([AudioInputDevice]) -> Void)?>(nil)
    private let listenerQueue = DispatchQueue(label: "com.acidscope.audio.input.listener")
    private var devicesListenerBlock: AudioObjectPropertyListenerBlock?

    public var onDevicesChanged: (@Sendable ([AudioInputDevice]) -> Void)? {
        get { onDevicesChangedBox.withLock { $0 } }
        set { onDevicesChangedBox.withLock { $0 = newValue } }
    }

    private struct CaptureState {
        var deviceID: AudioDeviceID = kAudioObjectUnknown
        var deviceUID: String?
        var ioProcID: AudioDeviceIOProcID?
        var sampleRate: Double = 48_000.0
        var channelOffset: Int = 0
        var isRunning: Bool = false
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
            let ring = self.ringBuffer
            let offset = max(0, channelOffset)

            var ioProcID: AudioDeviceIOProcID?
            let createStatus = AudioDeviceCreateIOProcIDWithBlock(&ioProcID, resolvedID, nil) { _, inInputData, _, _, _ in
                let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
                guard abl.count > 0, let first = abl.first, first.mNumberChannels > 0 else { return }
                let frameCount = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * Int(first.mNumberChannels))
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

            stateLock.withLock { state in
                state.deviceID = resolvedID
                state.deviceUID = uid
                state.ioProcID = createdProc
                state.sampleRate = sr
                state.channelOffset = offset
                state.isRunning = true
            }
        }
    }

    public func stop() {
        lifecycleLock.withLock { _ in
            stopLocked()
        }
    }

    private func stopLocked() {
        let snapshot = stateLock.withLock { state -> (AudioDeviceID, AudioDeviceIOProcID?) in
            let id = state.deviceID
            let proc = state.ioProcID
            state.deviceID = kAudioObjectUnknown
            state.deviceUID = nil
            state.ioProcID = nil
            state.isRunning = false
            return (id, proc)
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
            let callback = self.onDevicesChangedBox.withLock { $0 }
            callback?(Self.enumerateInputDevices())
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
