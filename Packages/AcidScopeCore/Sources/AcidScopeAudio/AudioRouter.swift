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

    // Lightweight 1-pole stereo crossover state (render-thread owned)
    private var lpBassL: Float = 0.0
    private var lpMidL: Float = 0.0
    private var lpBassR: Float = 0.0
    private var lpMidR: Float = 0.0

    public init(initialSettings: AudioSettings = AudioSettings()) {
        self.settingsBox = Mutex(Self.clamped(initialSettings))
    }

    public var settings: AudioSettings {
        get { settingsBox.withLock { $0 } }
        set {
            let clamped = Self.clamped(newValue)
            settingsBox.withLock { $0 = clamped }
        }
    }

    private static func clamped(_ value: AudioSettings) -> AudioSettings {
        let gain = value.gainDb.isFinite ? min(max(value.gainDb, -24.0), 24.0) : 0.0
        let bass = value.bassSensitivity.isFinite ? min(max(value.bassSensitivity, 0.0), 3.0) : 1.0
        let mid = value.midSensitivity.isFinite ? min(max(value.midSensitivity, 0.0), 3.0) : 1.0
        let treble = value.trebleSensitivity.isFinite ? min(max(value.trebleSensitivity, 0.0), 3.0) : 1.0
        return AudioSettings(
            gainDb: gain,
            agcEnabled: value.agcEnabled,
            isMuted: value.isMuted,
            bassSensitivity: bass,
            midSensitivity: mid,
            trebleSensitivity: treble
        )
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

        let bassSens = Float(current.bassSensitivity)
        let midSens = Float(current.midSensitivity)
        let trebSens = Float(current.trebleSensitivity)
        let isUnityBands = abs(bassSens - 1.0) < 0.0001
            && abs(midSens - 1.0) < 0.0001
            && abs(trebSens - 1.0) < 0.0001

        var sumSqPreL: Float = 0
        var sumSqPreR: Float = 0
        var sumSqL: Float = 0
        var sumSqR: Float = 0
        var peakL: Float = 0
        var peakR: Float = 0
        var sumSqBass: Float = 0
        var sumSqMid: Float = 0
        var sumSqTreb: Float = 0

        let activeGain = linearGain * (current.agcEnabled ? agcGain : 1.0)

        for i in 0..<frameCount {
            // Soft clamp to [-1, 1] to keep MilkDrop waveforms clean under high gain
            let preL = min(max(samples[i * 2] * activeGain, -1.0), 1.0)
            let preR = min(max(samples[i * 2 + 1] * activeGain, -1.0), 1.0)
            sumSqPreL += preL * preL
            sumSqPreR += preR * preR

            lpBassL += alphaBass * (preL - lpBassL)
            lpMidL += alphaMid * (preL - lpMidL)
            lpBassR += alphaBass * (preR - lpBassR)
            lpMidR += alphaMid * (preR - lpMidR)

            let bassL = lpBassL * bassSens
            let midL = (lpMidL - lpBassL) * midSens
            let trebL = (preL - lpMidL) * trebSens

            let bassR = lpBassR * bassSens
            let midR = (lpMidR - lpBassR) * midSens
            let trebR = (preR - lpMidR) * trebSens

            let l: Float
            let r: Float
            if isUnityBands {
                l = preL
                r = preR
            } else {
                l = min(max(bassL + midL + trebL, -1.0), 1.0)
                r = min(max(bassR + midR + trebR, -1.0), 1.0)
            }
            samples[i * 2] = l
            samples[i * 2 + 1] = r

            let al = abs(l)
            let ar = abs(r)
            if al > peakL { peakL = al }
            if ar > peakR { peakR = ar }
            sumSqL += l * l
            sumSqR += r * r

            let monoBass = 0.5 * (bassL + bassR)
            let monoMid = 0.5 * (midL + midR)
            let monoTreb = 0.5 * (trebL + trebR)

            sumSqBass += monoBass * monoBass
            sumSqMid += monoMid * monoMid
            sumSqTreb += monoTreb * monoTreb
        }

        let invN = 1.0 / Float(frameCount)
        let rmsL = sqrt(sumSqL * invN)
        let rmsR = sqrt(sumSqR * invN)
        let preCombinedRMS = 0.5 * (sqrt(sumSqPreL * invN) + sqrt(sumSqPreR * invN))

        // Update AGC envelope follower using pre-AGC, pre-band level estimate
        if current.agcEnabled {
            let inputRMS = (agcGain > 0.0001) ? (preCombinedRMS / agcGain) : preCombinedRMS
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
