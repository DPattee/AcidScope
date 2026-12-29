import Foundation

/// Pure, deterministic frame-pacing policy unifying local display VSync coupling,
/// mixed-FPS simultaneous Local + NDI cadence (including 59.94 fps broadcast rates),
/// and headless NDI-only scheduling.
public enum FramePacingPolicy {
    /// Clamps requested local display FPS to the physical screen's maximum refresh rate.
    public static func effectiveLocalDisplayFPS(
        requestedFPS: Int,
        screenMaximumFPS: Int?
    ) -> Double {
        let clampedRequested = Double(max(15, min(requestedFPS, 240)))
        guard let screenMax = screenMaximumFPS, screenMax > 0 else {
            return clampedRequested
        }
        return min(clampedRequested, Double(screenMax))
    }

    /// Returns true when the OpenGL render thread should couple directly to the local display VSync.
    /// Disables display-sync when NDI is enabled and either runs faster than the local display
    /// or is not an exact integer divisor of the physical local display rate (e.g. 60 Hz display + 59.94 fps NDI).
    public static func shouldUseDisplaySync(
        visualizerVisible: Bool,
        localEffectiveFPS: Double,
        ndiEnabled: Bool,
        ndiFPS: Double
    ) -> Bool {
        guard visualizerVisible else { return false }
        guard ndiEnabled else { return true }
        let safeNDI = max(1.0, ndiFPS)
        let ratio = localEffectiveFPS / safeNDI
        let nearest = ratio.rounded()
        return nearest >= 1.0 && abs(ratio - nearest) < 0.0005
    }

    /// Computes the render thread's target FPS across local-only, headless NDI-only, and simultaneous modes.
    public static func effectiveRenderTargetFPS(
        visualizerVisible: Bool,
        localEffectiveFPS: Double,
        ndiEnabled: Bool,
        ndiFPS: Double
    ) -> Double {
        let safeNDI = max(1.0, min(ndiFPS, 120.0))
        if visualizerVisible && ndiEnabled {
            let multiple = max(1.0, (localEffectiveFPS / safeNDI).rounded())
            return min(120.0, safeNDI * multiple)
        }
        if visualizerVisible {
            return max(1.0, min(localEffectiveFPS, 120.0))
        }
        if ndiEnabled {
            return safeNDI
        }
        return max(1.0, min(localEffectiveFPS, 120.0))
    }

    /// Converts a floating-point NDI frame rate to exact broadcast numerator/denominator integers.
    public static func fpsFraction(for fps: Double) -> (num: Int32, den: Int32) {
        if abs(fps - 59.94) < 0.02 {
            return (60_000, 1_001)
        }
        if abs(fps - 29.97) < 0.02 {
            return (30_000, 1_001)
        }
        if abs(fps - 23.976) < 0.02 {
            return (24_000, 1_001)
        }
        let rounded = fps.rounded()
        if abs(fps - rounded) < 0.005 {
            return (Int32(max(1, rounded)) * 1_000, 1_000)
        }
        return (Int32(max(1, (fps * 1_000.0).rounded())), 1_000)
    }
}
