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
    public let revocationDurationNanos: UInt64

    private struct EvalState {
        var status: AudioPermissionStatus = .unknown
        var silentWithOutputSinceNanos: UInt64?
        var lastObservedNonSilentNanos: UInt64 = 0
    }

    private let lastNonSilentNanos = Atomic<UInt64>(0)
    private let activeSinceNanos = Atomic<UInt64>(0)
    private let hasSeenNonZero = Atomic<Bool>(false)
    private let callbackCount = Atomic<UInt64>(0)
    private let evalBox = Mutex<EvalState>(EvalState())

    public init(
        silenceThreshold: Float = 1e-6,
        triggerDurationSeconds: Double = 2.0,
        revocationDurationSeconds: Double = 8.0
    ) {
        self.silenceThreshold = silenceThreshold
        self.triggerDurationNanos = UInt64(max(0.1, triggerDurationSeconds) * 1_000_000_000.0)
        self.revocationDurationNanos = UInt64(max(0.1, revocationDurationSeconds) * 1_000_000_000.0)
    }

    /// Resets state when starting or stopping a tap.
    public func reset(nowNanos: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        activeSinceNanos.store(nowNanos, ordering: .releasing)
        lastNonSilentNanos.store(0, ordering: .releasing)
        hasSeenNonZero.store(false, ordering: .releasing)
        callbackCount.store(0, ordering: .releasing)
        evalBox.withLock { $0 = EvalState() }
    }

    /// Called from the real-time audio IOProc. Strictly lock-free and allocation-free.
    @inline(__always)
    public func recordBuffer(maxAbsSample: Float, nowNanos: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        callbackCount.wrappingAdd(1, ordering: .relaxed)
        if maxAbsSample >= silenceThreshold {
            lastNonSilentNanos.store(nowNanos, ordering: .releasing)
            hasSeenNonZero.store(true, ordering: .releasing)
        }
    }

    public var currentStatus: AudioPermissionStatus {
        evalBox.withLock { $0.status }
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
        let lastNonZero = lastNonSilentNanos.load(ordering: .acquiring)

        return evalBox.withLock { state in
            if sawSignal && lastNonZero > state.lastObservedNonSilentNanos {
                state.lastObservedNonSilentNanos = lastNonZero
                state.silentWithOutputSinceNanos = nil
                state.status = .granted
            } else if !systemOutputActive {
                state.silentWithOutputSinceNanos = nil
                state.status = sawSignal ? .granted : .unknown
            } else {
                let start = state.silentWithOutputSinceNanos ?? nowNanos
                state.silentWithOutputSinceNanos = start
                let required = sawSignal ? revocationDurationNanos : triggerDurationNanos
                if nowNanos >= start && (nowNanos &- start) >= required {
                    state.status = .deniedOrSilent
                } else {
                    state.status = sawSignal ? .granted : .unknown
                }
            }
            return state.status
        }
    }
}
