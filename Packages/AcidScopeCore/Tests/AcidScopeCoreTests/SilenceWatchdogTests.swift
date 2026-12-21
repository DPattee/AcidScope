import AcidScopeProtocol
import Foundation
import Testing
@testable import AcidScopeAudio

struct SilenceWatchdogTests {
    @Test func detectsSustainedSilenceAndRecoversOnSignal() {
        let watchdog = SilenceWatchdog(silenceThreshold: 1e-6, triggerDurationSeconds: 2.0)
        let t0: UInt64 = 1_000_000_000
        watchdog.reset(nowNanos: t0)

        // Initially unknown when output becomes active
        #expect(watchdog.evaluate(nowNanos: t0, systemOutputActive: true) == .unknown)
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

    @Test func delayedPlaybackStartDoesNotFalsePositive() {
        let watchdog = SilenceWatchdog(silenceThreshold: 1e-6, triggerDurationSeconds: 2.0)
        let t0: UInt64 = 1_000_000_000
        let sec: UInt64 = 1_000_000_000
        watchdog.reset(nowNanos: t0)

        // Tap sits idle with no audio output for 5 seconds
        #expect(watchdog.evaluate(nowNanos: t0 + 5 * sec, systemOutputActive: false) == .unknown)

        // Playback starts at t0 + 5s; must wait full 2s before flagging deniedOrSilent
        #expect(watchdog.evaluate(nowNanos: t0 + 5 * sec, systemOutputActive: true) == .unknown)
        #expect(watchdog.evaluate(nowNanos: t0 + 6 * sec + 900_000_000, systemOutputActive: true) == .unknown)
        #expect(watchdog.evaluate(nowNanos: t0 + 7 * sec + 100_000_000, systemOutputActive: true) == .deniedOrSilent)
    }

    @Test func detectsMidSessionRevocationAndRecovers() {
        let watchdog = SilenceWatchdog(
            silenceThreshold: 1e-6,
            triggerDurationSeconds: 2.0,
            revocationDurationSeconds: 8.0
        )
        let t0: UInt64 = 1_000_000_000
        let sec: UInt64 = 1_000_000_000
        watchdog.reset(nowNanos: t0)

        // Establish granted state
        watchdog.recordBuffer(maxAbsSample: 0.3, nowNanos: t0 + 500_000_000)
        #expect(watchdog.evaluate(nowNanos: t0 + sec, systemOutputActive: true) == .granted)

        // Short quiet gap while output is active remains granted
        #expect(watchdog.evaluate(nowNanos: t0 + 2 * sec, systemOutputActive: true) == .granted)
        #expect(watchdog.evaluate(nowNanos: t0 + 5 * sec, systemOutputActive: true) == .granted)

        // Sustained silence >= 8s while output is active flips to deniedOrSilent
        #expect(watchdog.evaluate(nowNanos: t0 + 10 * sec + 100_000_000, systemOutputActive: true) == .deniedOrSilent)

        // Any subsequent non-zero sample immediately restores granted
        watchdog.recordBuffer(maxAbsSample: 0.2, nowNanos: t0 + 10 * sec + 500_000_000)
        #expect(watchdog.evaluate(nowNanos: t0 + 11 * sec, systemOutputActive: true) == .granted)
    }
}
