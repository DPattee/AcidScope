import AcidScopeProtocol
import Foundation
import Testing
@testable import AcidScopeAudio

struct SilenceWatchdogTests {
    @Test func detectsSustainedSilenceAndRecoversOnSignal() {
        let watchdog = SilenceWatchdog(silenceThreshold: 1e-6, triggerDurationSeconds: 2.0)
        let t0: UInt64 = 1_000_000_000
        watchdog.reset(nowNanos: t0)

        // Initially unknown
        #expect(watchdog.evaluate(nowNanos: t0 + 500_000_000, systemOutputActive: true) == .unknown)

        // All-zero buffers for 2.1s while system output is active -> deniedOrSilent
        watchdog.recordBuffer(maxAbsSample: 0, nowNanos: t0 + 1_000_000_000)
        #expect(watchdog.evaluate(nowNanos: t0 + 1_500_000_000, systemOutputActive: true) == .unknown)
        #expect(watchdog.evaluate(nowNanos: t0 + 2_100_000_000, systemOutputActive: true) == .deniedOrSilent)

        // If system output is NOT active, do not flag as deniedOrSilent
        watchdog.reset(nowNanos: t0)
        #expect(watchdog.evaluate(nowNanos: t0 + 5_000_000_000, systemOutputActive: false) == .unknown)

        // Receiving non-zero audio immediately flips status to granted
        watchdog.recordBuffer(maxAbsSample: 0.25, nowNanos: t0 + 2_200_000_000)
        #expect(watchdog.evaluate(nowNanos: t0 + 2_300_000_000, systemOutputActive: true) == .granted)
        #expect(watchdog.totalCallbacks == 1)
    }
}
