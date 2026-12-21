import AcidScopeProtocol
import Foundation
import Synchronization

/// Conditions incoming stereo PCM (gain, AGC, mute) and computes RMS, Peak, and 3-band energy meters.
/// Designed to run on the Render Thread with zero heap allocations.
public final class AudioRouter: @unchecked Sendable {
    private let settingsBox: Mutex<AudioSettings>
    private let lastEmitTimeNanos = Atomic<UInt64>(0)

    // AGC envelope state (render-thread owned)
    private var agcGain: Float = 1.0
    private let agcTargetRMS: Float = 0.25118864 // -12 dBFS
    private let agcMinGain: Float = 0.25
    private let agcMaxGain: Float = 8.0
    private let agcNoiseFloor: Float = 0.001 // -60 dBFS

    // Lightweight 1-pole crossover state (render-thread owned)
    private var lpBass: Float = 0.0
    private var lpMid: Float = 0.0

    public init(initialSettings: AudioSettings = AudioSettings()) {
        self.settingsBox = Mutex(initialSettings)
    }

    public var settings: AudioSettings {
        get { settingsBox.withLock { $0 } }
        set {
            let clamped = AudioSettings(
                gainDb: min(max(newValue.gainDb, -24.0), 24.0),
                agcEnabled: newValue.agcEnabled,
                isMuted: newValue.isMuted
            )
            settingsBox.withLock { $0 = clamped }
        }
    }

    /// Processes interleaved stereo Float32 samples in place and returns normalized `[0, 1]` meter telemetry.
    public func process(
        samples: UnsafeMutablePointer<Float>,
        frameCount: Int,
        sampleRate: Double = 48_000.0
    ) -> AudioLevels {
        guard frameCount > 0 else {
            return AudioLevels(rmsL: 0, rmsR: 0, peakL: 0, peakR: 0, bass: 0, mid: 0, treble: 0, isSilent: true)
        }

        let current = settingsBox.withLock { $0 }
        if current.isMuted {
            samples.update(repeating: 0, count: frameCount * 2)
            return AudioLevels(rmsL: 0, rmsR: 0, peakL: 0, peakR: 0, bass: 0, mid: 0, treble: 0, isSilent: true)
        }

        let linearGain = Float(pow(10.0, current.gainDb / 20.0))
        let sr = max(8_000.0, sampleRate)
        let alphaBass = Float(1.0 - exp(-2.0 * Double.pi * 250.0 / sr))
        let alphaMid = Float(1.0 - exp(-2.0 * Double.pi * 2_500.0 / sr))

        var sumSqL: Float = 0
        var sumSqR: Float = 0
        var peakL: Float = 0
        var peakR: Float = 0
        var sumSqBass: Float = 0
        var sumSqMid: Float = 0
        var sumSqTreb: Float = 0

        let activeGain = linearGain * (current.agcEnabled ? agcGain : 1.0)

        for i in 0..<frameCount {
            var l = samples[i * 2] * activeGain
            var r = samples[i * 2 + 1] * activeGain

            // Soft clamp to [-1, 1] to keep MilkDrop waveforms clean under high gain
            l = min(max(l, -1.0), 1.0)
            r = min(max(r, -1.0), 1.0)
            samples[i * 2] = l
            samples[i * 2 + 1] = r

            let al = abs(l)
            let ar = abs(r)
            if al > peakL { peakL = al }
            if ar > peakR { peakR = ar }
            sumSqL += l * l
            sumSqR += r * r

            let mono = 0.5 * (l + r)
            lpBass += alphaBass * (mono - lpBass)
            lpMid += alphaMid * (mono - lpMid)
            let bass = lpBass
            let mid = lpMid - lpBass
            let treb = mono - lpMid

            sumSqBass += bass * bass
            sumSqMid += mid * mid
            sumSqTreb += treb * treb
        }

        let invN = 1.0 / Float(frameCount)
        let rmsL = sqrt(sumSqL * invN)
        let rmsR = sqrt(sumSqR * invN)
        let combinedRMS = 0.5 * (rmsL + rmsR)

        // Update AGC envelope follower using pre-AGC level estimate
        if current.agcEnabled {
            let inputRMS = (agcGain > 0.0001) ? (combinedRMS / agcGain) : combinedRMS
            if inputRMS > agcNoiseFloor {
                let desired = min(max(agcTargetRMS / inputRMS, agcMinGain), agcMaxGain)
                // Faster attack (attenuation) than release (boost)
                let coeff: Float = (desired < agcGain) ? 0.25 : 0.04
                agcGain += (desired - agcGain) * coeff
            }
        } else {
            agcGain = 1.0
        }

        let isSilent = max(peakL, peakR) < 0.0005
        return AudioLevels(
            rmsL: Double(min(max(rmsL, 0), 1)),
            rmsR: Double(min(max(rmsR, 0), 1)),
            peakL: Double(min(max(peakL, 0), 1)),
            peakR: Double(min(max(peakR, 0), 1)),
            bass: Double(min(max(sqrt(sumSqBass * invN) * 2.0, 0), 1)),
            mid: Double(min(max(sqrt(sumSqMid * invN) * 2.5, 0), 1)),
            treble: Double(min(max(sqrt(sumSqTreb * invN) * 3.0, 0), 1)),
            isSilent: isSilent
        )
    }

    /// Returns true at most once per ~66ms (15 Hz) to throttle meter broadcasts.
    public func shouldEmitLevels(nowNanos: UInt64 = DispatchTime.now().uptimeNanoseconds, minIntervalNanos: UInt64 = 66_666_667) -> Bool {
        let last = lastEmitTimeNanos.load(ordering: .relaxed)
        if nowNanos >= last &+ minIntervalNanos || nowNanos < last {
            lastEmitTimeNanos.store(nowNanos, ordering: .relaxed)
            return true
        }
        return false
    }
}
