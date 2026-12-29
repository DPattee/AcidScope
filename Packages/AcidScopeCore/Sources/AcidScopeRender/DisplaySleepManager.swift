import Foundation
import IOKit.pwr_mgt
import Synchronization

/// Power/activity tier for headless or simultaneous NDI streaming (prevents macOS App Nap).
public enum NDIActivityTier: Equatable, Sendable {
    case none
    case standby
    case streaming
}

/// Manages `IOPMAssertion` (preventing display sleep while local visualization is active)
/// and `ProcessInfo` activity assertions (preventing App Nap / idle sleep during NDI standby or streaming).
public final class DisplaySleepManager: @unchecked Sendable {
    private struct PowerState: @unchecked Sendable {
        var displayAssertionID: IOPMAssertionID = 0
        var ndiTier: NDIActivityTier = .none
        var ndiActivityToken: NSObjectProtocol?
    }

    private let stateBox = Mutex<PowerState>(PowerState())

    public init() {}

    deinit {
        releaseAll()
    }

    public func preventSleep(reason: String = "AcidScope live visualization active") {
        stateBox.withLock { state in
            guard state.displayAssertionID == 0 else { return }
            var newID: IOPMAssertionID = 0
            let result = IOPMAssertionCreateWithName(
                kIOPMAssertionTypeNoDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                reason as CFString,
                &newID
            )
            if result == kIOReturnSuccess {
                state.displayAssertionID = newID
            }
        }
    }

    public func allowSleep() {
        stateBox.withLock { state in
            guard state.displayAssertionID != 0 else { return }
            IOPMAssertionRelease(state.displayAssertionID)
            state.displayAssertionID = 0
        }
    }

    public func updateNDIActivity(tier: NDIActivityTier) {
        stateBox.withLock { state in
            guard state.ndiTier != tier else { return }
            if let existing = state.ndiActivityToken {
                ProcessInfo.processInfo.endActivity(existing)
                state.ndiActivityToken = nil
            }
            state.ndiTier = tier
            switch tier {
            case .none:
                break
            case .standby:
                state.ndiActivityToken = ProcessInfo.processInfo.beginActivity(
                    options: .userInitiatedAllowingIdleSystemSleep,
                    reason: "AcidScope NDI standby receiver polling"
                )
            case .streaming:
                state.ndiActivityToken = ProcessInfo.processInfo.beginActivity(
                    options: [.userInitiated, .latencyCritical],
                    reason: "AcidScope live NDI video output"
                )
            }
        }
    }

    public func releaseAll() {
        allowSleep()
        updateNDIActivity(tier: .none)
    }
}
