import AcidScopeProtocol
import Foundation
import Synchronization

/// Conditions incoming stereo PCM (gain, AGC, mute, 3-band reactivity) and computes RMS, Peak,
/// and 3-band energy meters. Designed to run on the Render Thread with zero heap allocations.
public final class AudioRouter: @unchecked Sendable {
    private struct CompiledSettings: Sendable {
        let settings: AudioSettings
        let linearGain: Float
        let bassSens: Float
        let midSens: Float
        let trebSens: Float
        let isUnityBands: Bool

        init(_ raw: AudioSettings) {
            let safe = AudioSettings(
                gainDb: raw.gainDb.isFinite ? raw.gainDb : 0.0,
                agcEnabled: raw.agcEnabled,
                isMuted: raw.isMuted,
                bassSensitivity: raw.bassSensitivity.isFinite ? raw.bassSensitivity : 1.0,
                midSensitivity: raw.midSensitivity.isFinite ? raw.midSensitivity : 1.0,
                trebleSensitivity: raw.trebleSensitivity.isFinite ? raw.trebleSensitivity : 1.0
            ).clamped()
            self.settings = safe
            self.linearGain = Float(pow(10.0, safe.gainDb / 20.0))
            self.bassSens = Float(safe.bassSensitivity)
            self.midSens = Float(safe.midSensitivity)
            self.trebSens = Float(safe.trebleSensitivity)
            self.isUnityBands = abs(self.bassSens - 1.0) < 0.0001
                && abs(self.midSens - 1.0) < 0.0001
                && abs(self.trebSens - 1.0) < 0.0001
        }
    }

    private let settingsBox: Mutex<CompiledSettings>
    private let lastEmitTimeNanos = Atomic<UInt64>(0)
    private let pendingDSPReset = Atomic<Bool>(false)

    // AGC envelope state (render-thread owned)
    private var agcGain: Float = 1.0
    private let agcTargetRMS: Float = 0.25118864 // -12 dBFS
    private let agcMinGain: Float = 0.25
    private let agcMaxGain: Float = 8.0
    private let agcNoiseFloor: Float = 0.001 // -60 dBFS
    private let agcAttackTauSec: Double = 0.06
    private let agcReleaseTauSec: Double = 0.40

    // Lightweight 1-pole stereo crossover state (render-thread owned)
    private var cachedSampleRate: Double = 0.0
    private var alphaBass: Float = 0.0
    private var alphaMid: Float = 0.0
    private var lpBassL: Float = 0.0
    private var lpMidL: Float = 0.0
    private var lpBassR: Float = 0.0
    private var lpMidR: Float = 0.0

    public init(initialSettings: AudioSettings = AudioSettings()) {
        self.settingsBox = Mutex(CompiledSettings(initialSettings))
    }

    public var settings: AudioSettings {
        get { settingsBox.withLock { $0.settings } }
        set {
            let compiled = CompiledSettings(newValue)
            settingsBox.withLock { $0 = compiled }
        }
    }

    /// Requests that the render thread clear IIR filter & AGC envelope state on the next `process()` call.
    /// Thread-safe to call from any thread (e.g., on source switch).
    public func resetDSPState() {
        pendingDSPReset.store(true, ordering: .releasing)
    }

    /// Processes interleaved stereo Float32 samples in place and returns normalized `[0, 1]` meter telemetry.
    public func process(
        samples: UnsafeMutablePointer<Float>,
        frameCount: Int,
        sampleRate: Double = 48_000.0
    ) -> AudioLevels {
        if pendingDSPReset.exchange(false, ordering: .acquiring) {
            agcGain = 1.0
            lpBassL = 0
            lpMidL = 0
            lpBassR = 0
            lpMidR = 0
        }

        guard frameCount > 0 else {
            return .silent
        }

        let compiled = settingsBox.withLock { $0 }
        let current = compiled.settings
        if current.isMuted {
            samples.update(repeating: 0, count: frameCount * 2)
            return .silent
        }

        let sr = max(8_000.0, sampleRate)
        if sr != cachedSampleRate {
            cachedSampleRate = sr
            alphaBass = Float(1.0 - exp(-2.0 * Double.pi * 250.0 / sr))
            alphaMid = Float(1.0 - exp(-2.0 * Double.pi * 2_500.0 / sr))
        }

        let linearGain = compiled.linearGain
        let bassSens = compiled.bassSens
        let midSens = compiled.midSens
        let trebSens = compiled.trebSens
        let isUnityBands = compiled.isUnityBands
        let aBass = alphaBass
        let aMid = alphaMid
        let activeGain = linearGain * (current.agcEnabled ? agcGain : 1.0)

        var sumSqInputL: Float = 0
        var sumSqInputR: Float = 0
        var sumSqL: Float = 0
        var sumSqR: Float = 0
        var peakL: Float = 0
        var peakR: Float = 0
        var sumSqBass: Float = 0
        var sumSqMid: Float = 0
        var sumSqTreb: Float = 0

        var bL = lpBassL
        var mL = lpMidL
        var bR = lpBassR
        var mR = lpMidR

        for i in 0..<frameCount {
            let rawL = samples[i * 2]
            let rawR = samples[i * 2 + 1]

            // Measure pre-AGC, unclamped input energy so AGC accurately attenuates clipping signals.
            let inL = rawL * linearGain
            let inR = rawR * linearGain
            sumSqInputL += inL * inL
            sumSqInputR += inR * inR

            // Clamp to [-1, 1] to keep MilkDrop waveforms clean under high gain.
            let preL = min(max(rawL * activeGain, -1.0), 1.0)
            let preR = min(max(rawR * activeGain, -1.0), 1.0)

            bL += aBass * (preL - bL)
            mL += aMid * (preL - mL)
            bR += aBass * (preR - bR)
            mR += aMid * (preR - mR)

            let bassL = bL * bassSens
            let midL = (mL - bL) * midSens
            let trebL = (preL - mL) * trebSens

            let bassR = bR * bassSens
            let midR = (mR - bR) * midSens
            let trebR = (preR - mR) * trebSens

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

        // Flush denormals in IIR state to avoid subnormal slowdowns during prolonged silence.
        lpBassL = abs(bL) < 1e-20 ? 0 : bL
        lpMidL = abs(mL) < 1e-20 ? 0 : mL
        lpBassR = abs(bR) < 1e-20 ? 0 : bR
        lpMidR = abs(mR) < 1e-20 ? 0 : mR

        let invN = 1.0 / Float(frameCount)
        let rmsL = sqrt(sumSqL * invN)
        let rmsR = sqrt(sumSqR * invN)

        // Chunk-size and sample-rate invariant AGC envelope follower on unclamped pre-AGC input RMS.
        if current.agcEnabled {
            let inputRMS = 0.5 * (sqrt(sumSqInputL * invN) + sqrt(sumSqInputR * invN))
            if inputRMS > agcNoiseFloor {
                let desired = min(max(agcTargetRMS / inputRMS, agcMinGain), agcMaxGain)
                let dt = Double(frameCount) / sr
                let tau = (desired < agcGain) ? agcAttackTauSec : agcReleaseTauSec
                let coeff = Float(1.0 - exp(-dt / tau))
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
    public func shouldEmitLevels(
        nowNanos: UInt64 = DispatchTime.now().uptimeNanoseconds,
        minIntervalNanos: UInt64 = 66_666_667
    ) -> Bool {
        let last = lastEmitTimeNanos.load(ordering: .relaxed)
        if nowNanos >= last &+ minIntervalNanos || nowNanos < last {
            lastEmitTimeNanos.store(nowNanos, ordering: .relaxed)
            return true
        }
        return false
    }
}
