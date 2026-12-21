import Foundation
import IOKit.pwr_mgt
import Synchronization

/// Manages an `IOPMAssertion` to prevent macOS display sleep while live visualization is active.
public final class DisplaySleepManager: @unchecked Sendable {
    private let assertionID = Mutex<IOPMAssertionID>(0)

    public init() {}

    deinit {
        allowSleep()
    }

    public func preventSleep(reason: String = "AcidScope live visualization active") {
        assertionID.withLock { id in
            guard id == 0 else { return }
            var newID: IOPMAssertionID = 0
            let result = IOPMAssertionCreateWithName(
                kIOPMAssertionTypeNoDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                reason as CFString,
                &newID
            )
            if result == kIOReturnSuccess {
                id = newID
            }
        }
    }

    public func allowSleep() {
        assertionID.withLock { id in
            guard id != 0 else { return }
            IOPMAssertionRelease(id)
            id = 0
        }
    }
}
