import AcidScopeProtocol
import Foundation
import Observation

/// Isolated high-frequency observable store for live audio meters (15 Hz) and render metrics (1 Hz).
/// Keeping telemetry separate from `AcidScopeAppController` structurally prevents SwiftUI views
/// from accidentally re-evaluating at 15 Hz unless they explicitly observe `controller.telemetry`.
@MainActor
@Observable
public final class TelemetryStore {
    public var audioLevels: AudioLevels = .silent
    public var metrics: RenderMetrics = RenderMetrics()

    public init() {}
}
