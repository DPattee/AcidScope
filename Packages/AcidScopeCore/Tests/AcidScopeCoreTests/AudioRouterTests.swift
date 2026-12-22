import AcidScopeProtocol
import Foundation
import Testing
@testable import AcidScopeAudio

struct AudioRouterTests {
    private static func sineStereo(freq: Double, amp: Float, frames: Int = 2048, sampleRate: Double = 48_000) -> [Float] {
        var samples = [Float](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            let v = Float(sin(2.0 * .pi * freq * Double(i) / sampleRate)) * amp
            samples[i * 2] = v
            samples[i * 2 + 1] = v
        }
        return samples
    }

    @Test func gainAndMuteWorkProperly() {
        let router = AudioRouter(initialSettings: AudioSettings(gainDb: 6.0, agcEnabled: false, isMuted: false))
        var samples = Self.sineStereo(freq: 440, amp: 0.25)
        let boosted = samples.withUnsafeMutableBufferPointer {
            router.process(samples: $0.baseAddress!, frameCount: 2048)
        }
        // +6 dB ~= 2x amplitude -> peak ~= 0.5
        #expect(boosted.peakL > 0.45 && boosted.peakL < 0.55)
        #expect(!boosted.isSilent)

        router.settings = AudioSettings(gainDb: 0.0, agcEnabled: false, isMuted: true)
        var muteBuf = Self.sineStereo(freq: 440, amp: 0.8)
        let muted = muteBuf.withUnsafeMutableBufferPointer {
            router.process(samples: $0.baseAddress!, frameCount: 2048)
        }
        #expect(muted.isSilent)
        #expect(muted.peakL == 0)
        #expect(muteBuf.allSatisfy { $0 == 0 })
    }

    @Test func agcBoostsQuietSignal() {
        let router = AudioRouter(initialSettings: AudioSettings(gainDb: 0.0, agcEnabled: true, isMuted: false))
        var initialRMS = 0.0
        var finalRMS = 0.0
        for iter in 0..<25 {
            var quiet = Self.sineStereo(freq: 300, amp: 0.04)
            let levels = quiet.withUnsafeMutableBufferPointer {
                router.process(samples: $0.baseAddress!, frameCount: 2048)
            }
            if iter == 0 { initialRMS = levels.rmsL }
            finalRMS = levels.rmsL
        }
        #expect(finalRMS > initialRMS * 3.0)
    }

    @Test func threeBandCrossoverSeparatesFrequencies() {
        let bassRouter = AudioRouter(initialSettings: AudioSettings(gainDb: 0, agcEnabled: false, isMuted: false))
        var bass = Self.sineStereo(freq: 80, amp: 0.5, frames: 4096)
        let bassLevels = bass.withUnsafeMutableBufferPointer {
            bassRouter.process(samples: $0.baseAddress!, frameCount: 4096)
        }
        #expect(bassLevels.bass > bassLevels.mid)
        #expect(bassLevels.bass > bassLevels.treble)

        let trebRouter = AudioRouter(initialSettings: AudioSettings(gainDb: 0, agcEnabled: false, isMuted: false))
        var treb = Self.sineStereo(freq: 6_000, amp: 0.5, frames: 4096)
        let trebLevels = treb.withUnsafeMutableBufferPointer {
            trebRouter.process(samples: $0.baseAddress!, frameCount: 4096)
        }
        #expect(trebLevels.treble > trebLevels.bass)
        #expect(trebLevels.treble > trebLevels.mid)
    }

    @Test func bandSensitivityScalesBandMetersAndPCMAndClamps() {
        // Bass boost (2.0x) vs unity (1.0x) vs mute (0.0x)
        let unityBassRouter = AudioRouter(initialSettings: AudioSettings(gainDb: 0, agcEnabled: false, isMuted: false, bassSensitivity: 1.0))
        var unityBass = Self.sineStereo(freq: 80, amp: 0.2, frames: 4096)
        let unityBassLevels = unityBass.withUnsafeMutableBufferPointer {
            unityBassRouter.process(samples: $0.baseAddress!, frameCount: 4096)
        }

        let boostBassRouter = AudioRouter(initialSettings: AudioSettings(gainDb: 0, agcEnabled: false, isMuted: false, bassSensitivity: 2.0))
        var boostBass = Self.sineStereo(freq: 80, amp: 0.2, frames: 4096)
        let boostBassLevels = boostBass.withUnsafeMutableBufferPointer {
            boostBassRouter.process(samples: $0.baseAddress!, frameCount: 4096)
        }
        #expect(boostBassLevels.bass > unityBassLevels.bass * 1.8)
        #expect(boostBassLevels.rmsL > unityBassLevels.rmsL * 1.5)

        let zeroBassRouter = AudioRouter(initialSettings: AudioSettings(gainDb: 0, agcEnabled: false, isMuted: false, bassSensitivity: 0.0))
        var zeroBass = Self.sineStereo(freq: 80, amp: 0.2, frames: 4096)
        let zeroBassLevels = zeroBass.withUnsafeMutableBufferPointer {
            zeroBassRouter.process(samples: $0.baseAddress!, frameCount: 4096)
        }
        #expect(zeroBassLevels.bass == 0)

        // Independent mid scaling (800 Hz)
        let unityMidRouter = AudioRouter(initialSettings: AudioSettings(gainDb: 0, agcEnabled: false, isMuted: false, midSensitivity: 1.0))
        var unityMid = Self.sineStereo(freq: 800, amp: 0.2, frames: 4096)
        let unityMidLevels = unityMid.withUnsafeMutableBufferPointer {
            unityMidRouter.process(samples: $0.baseAddress!, frameCount: 4096)
        }

        let boostMidRouter = AudioRouter(initialSettings: AudioSettings(gainDb: 0, agcEnabled: false, isMuted: false, midSensitivity: 2.0))
        var boostMid = Self.sineStereo(freq: 800, amp: 0.2, frames: 4096)
        let boostMidLevels = boostMid.withUnsafeMutableBufferPointer {
            boostMidRouter.process(samples: $0.baseAddress!, frameCount: 4096)
        }
        #expect(boostMidLevels.mid > unityMidLevels.mid * 1.8)

        // Independent treble scaling (6000 Hz)
        let unityTrebRouter = AudioRouter(initialSettings: AudioSettings(gainDb: 0, agcEnabled: false, isMuted: false, trebleSensitivity: 1.0))
        var unityTreb = Self.sineStereo(freq: 6_000, amp: 0.2, frames: 4096)
        let unityTrebLevels = unityTreb.withUnsafeMutableBufferPointer {
            unityTrebRouter.process(samples: $0.baseAddress!, frameCount: 4096)
        }

        let boostTrebRouter = AudioRouter(initialSettings: AudioSettings(gainDb: 0, agcEnabled: false, isMuted: false, trebleSensitivity: 2.0))
        var boostTreb = Self.sineStereo(freq: 6_000, amp: 0.2, frames: 4096)
        let boostTrebLevels = boostTreb.withUnsafeMutableBufferPointer {
            boostTrebRouter.process(samples: $0.baseAddress!, frameCount: 4096)
        }
        #expect(boostTrebLevels.treble > unityTrebLevels.treble * 1.8)

        // Out-of-range sensitivities clamp to [0.0, 3.0]
        let clampedRouter = AudioRouter(initialSettings: AudioSettings(gainDb: 0, agcEnabled: false, isMuted: false, bassSensitivity: -1.0, midSensitivity: 10.0, trebleSensitivity: .nan))
        #expect(clampedRouter.settings.bassSensitivity == 0.0)
        #expect(clampedRouter.settings.midSensitivity == 3.0)
        #expect(clampedRouter.settings.trebleSensitivity == 1.0)
    }
}
