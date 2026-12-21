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
}
