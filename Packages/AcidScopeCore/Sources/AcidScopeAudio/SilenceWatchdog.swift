import AcidScopeProtocol
import Foundation
import Synchronization

/// Real-time-safe silence watchdog detecting silent Core Audio Process Tap streams
/// (which macOS returns with `noErr` when System Audio Recording permission is denied).
///
/// The audio IOProc only executes atomic stores — zero locks, zero allocations.
public final class SilenceWatchdog: @unchecked Sendable {
    public let silenceThreshold: Float
    public let triggerDurationNanos: UInt64

    private let lastNonSilentNanos = Atomic<UInt64>(0)
    private let activeSinceNanos = Atomic<UInt64>(0)
    private let hasSeenNonZero = Atomic<Bool>(false)
    private let callbackCount = Atomic<UInt64>(0)
    private let statusBox = Mutex<AudioPermissionStatus>(.unknown)

    public init(silenceThreshold: Float = 1e-6, triggerDurationSeconds: Double = 2.0) {
        self.silenceThreshold = silenceThreshold
        self.triggerDurationNanos = UInt64(max(0.1, triggerDurationSeconds) * 1_000_000_000.0)
    }

    /// Resets state when starting or stopping a tap.
    public func reset(nowNanos: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        activeSinceNanos.store(nowNanos, ordering: .releasing)
        lastNonSilentNanos.store(0, ordering: .releasing)
        hasSeenNonZero.store(false, ordering: .releasing)
        callbackCount.store(0, ordering: .releasing)
        statusBox.withLock { $0 = .unknown }
    }

    /// Called from the real-time audio IOProc. Strictly lock-free and allocation-free.
    @inline(__always)
    public func recordBuffer(maxAbsSample: Float, nowNanos: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        callbackCount.wrappingAdd(1, ordering: .relaxed)
        if maxAbsSample >= silenceThreshold {
            lastNonSilentNanos.store(nowNanos, ordering: .relaxed)
            hasSeenNonZero.store(true, ordering: .releasing)
        }
    }

    public var currentStatus: AudioPermissionStatus {
        statusBox.withLock { $0 }
    }

    public var totalCallbacks: UInt64 {
        callbackCount.load(ordering: .acquiring)
    }

    /// Evaluates whether the tap appears granted or denied/silent.
    /// - Returns: The updated `AudioPermissionStatus`.
    @discardableResult
    public func evaluate(
        nowNanos: UInt64 = DispatchTime.now().uptimeNanoseconds,
        systemOutputActive: Bool
    ) -> AudioPermissionStatus {
        let sawSignal = hasSeenNonZero.load(ordering: .acquiring)
        let lastNonZero = lastNonSilentNanos.load(ordering: .relaxed)
        let startedAt = activeSinceNanos.load(ordering: .acquiring)

        let next: AudioPermissionStatus
        if sawSignal {
            // If we have received real non-zero PCM, permission is definitely granted.
            // Only fall back to silent warning if silent for > triggerDuration while output is active?
            // Actually, once real audio arrived on this tap session, permission is granted.
            let _ = lastNonZero
            next = .granted
        } else if systemOutputActive && startedAt > 0 && nowNanos >= startedAt && (nowNanos &- startedAt) >= triggerDurationNanos {
            next = .deniedOrSilent
        } else {
            next = .unknown
        }

        statusBox.withLock { $0 = next }
        return next
    }
}
