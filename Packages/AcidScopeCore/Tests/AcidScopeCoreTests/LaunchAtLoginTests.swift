import Foundation
import Synchronization
import Testing
@testable import AcidScopeControl

private final class MockLaunchAtLoginProvider: LaunchAtLoginProvider {
    private struct State: Sendable {
        var currentStatus: LaunchAtLoginStatus
        var registerError: (any Error & Sendable)?
        var unregisterError: (any Error & Sendable)?
        var statusAfterRegister: LaunchAtLoginStatus?
        var statusAfterUnregister: LaunchAtLoginStatus?
        var registerCount: Int = 0
        var unregisterCount: Int = 0
        var openSettingsCount: Int = 0
    }

    private let state: Mutex<State>

    init(initialStatus: LaunchAtLoginStatus = .notRegistered) {
        self.state = Mutex(State(currentStatus: initialStatus))
    }

    var registerCount: Int { state.withLock { $0.registerCount } }
    var unregisterCount: Int { state.withLock { $0.unregisterCount } }
    var openSettingsCount: Int { state.withLock { $0.openSettingsCount } }

    func setStatus(_ status: LaunchAtLoginStatus) {
        state.withLock { $0.currentStatus = status }
    }

    func setRegisterBehavior(error: (any Error & Sendable)? = nil, nextStatus: LaunchAtLoginStatus? = nil) {
        state.withLock {
            $0.registerError = error
            $0.statusAfterRegister = nextStatus
        }
    }

    func setUnregisterBehavior(error: (any Error & Sendable)? = nil, nextStatus: LaunchAtLoginStatus? = nil) {
        state.withLock {
            $0.unregisterError = error
            $0.statusAfterUnregister = nextStatus
        }
    }

    func status() -> LaunchAtLoginStatus {
        state.withLock { $0.currentStatus }
    }

    func register() throws {
        let errorToThrow: (any Error & Sendable)? = state.withLock { s in
            s.registerCount += 1
            if let next = s.statusAfterRegister {
                s.currentStatus = next
            } else if s.registerError == nil {
                s.currentStatus = .enabled
            }
            return s.registerError
        }
        if let errorToThrow {
            throw errorToThrow
        }
    }

    func unregister() throws {
        let errorToThrow: (any Error & Sendable)? = state.withLock { s in
            s.unregisterCount += 1
            if let next = s.statusAfterUnregister {
                s.currentStatus = next
            } else if s.unregisterError == nil {
                s.currentStatus = .notRegistered
            }
            return s.unregisterError
        }
        if let errorToThrow {
            throw errorToThrow
        }
    }

    @MainActor
    func openSystemSettings() {
        state.withLock { $0.openSettingsCount += 1 }
    }
}

private enum MockLaunchAtLoginError: LocalizedError, Sendable {
    case permissionDenied
    case approvalRequired

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Operation not permitted"
        case .approvalRequired:
            return "Approval required in System Settings"
        }
    }
}

@MainActor
struct LaunchAtLoginTests {
    private func makeDefaults() -> (UserDefaults, String) {
        let suiteName = "com.acidscope.tests.launchatlogin.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (defaults, suiteName)
    }

    @Test func initialStatusReflectsProvider() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let mockEnabled = MockLaunchAtLoginProvider(initialStatus: .enabled)
        let controllerEnabled = AcidScopeAppController(
            userDefaults: defaults,
            autoStartControlServer: false,
            launchAtLoginProvider: mockEnabled
        )
        defer { controllerEnabled.shutdown() }
        #expect(controllerEnabled.launchAtLoginStatus == .enabled)
        #expect(controllerEnabled.isLaunchAtLoginEnabled == true)
        #expect(controllerEnabled.launchAtLoginError == nil)

        let mockNotFound = MockLaunchAtLoginProvider(initialStatus: .notFound)
        let controllerNotFound = AcidScopeAppController(
            userDefaults: defaults,
            autoStartControlServer: false,
            launchAtLoginProvider: mockNotFound
        )
        defer { controllerNotFound.shutdown() }
        #expect(controllerNotFound.launchAtLoginStatus == .notFound)
        #expect(controllerNotFound.isLaunchAtLoginEnabled == false)
    }

    @Test func enablingAndDisablingCallsProviderAndUpdatesState() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let mock = MockLaunchAtLoginProvider(initialStatus: .notRegistered)
        let controller = AcidScopeAppController(
            userDefaults: defaults,
            autoStartControlServer: false,
            launchAtLoginProvider: mock
        )
        defer { controller.shutdown() }

        controller.setLaunchAtLoginEnabled(true)
        #expect(mock.registerCount == 1)
        #expect(mock.unregisterCount == 0)
        #expect(controller.launchAtLoginStatus == .enabled)
        #expect(controller.isLaunchAtLoginEnabled == true)
        #expect(controller.launchAtLoginError == nil)

        controller.setLaunchAtLoginEnabled(false)
        #expect(mock.registerCount == 1)
        #expect(mock.unregisterCount == 1)
        #expect(controller.launchAtLoginStatus == .notRegistered)
        #expect(controller.isLaunchAtLoginEnabled == false)
        #expect(controller.launchAtLoginError == nil)
    }

    @Test func requiresApprovalTreatedAsEnabledEvenWhenRegisterThrows() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let mock = MockLaunchAtLoginProvider(initialStatus: .notRegistered)
        mock.setRegisterBehavior(
            error: MockLaunchAtLoginError.approvalRequired,
            nextStatus: .requiresApproval
        )
        let controller = AcidScopeAppController(
            userDefaults: defaults,
            autoStartControlServer: false,
            launchAtLoginProvider: mock
        )
        defer { controller.shutdown() }

        controller.setLaunchAtLoginEnabled(true)
        #expect(mock.registerCount == 1)
        #expect(controller.launchAtLoginStatus == .requiresApproval)
        #expect(controller.isLaunchAtLoginEnabled == true)
        #expect(controller.launchAtLoginError == nil)
    }

    @Test func registrationFailureRecordsErrorAndRefreshClearsOnRecovery() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let mock = MockLaunchAtLoginProvider(initialStatus: .notRegistered)
        mock.setRegisterBehavior(error: MockLaunchAtLoginError.permissionDenied, nextStatus: .notRegistered)
        let controller = AcidScopeAppController(
            userDefaults: defaults,
            autoStartControlServer: false,
            launchAtLoginProvider: mock
        )
        defer { controller.shutdown() }

        controller.setLaunchAtLoginEnabled(true)
        #expect(controller.launchAtLoginStatus == .notRegistered)
        #expect(controller.isLaunchAtLoginEnabled == false)
        #expect(controller.launchAtLoginError == "Operation not permitted")

        controller.refreshLaunchAtLoginStatus()
        #expect(controller.launchAtLoginError == nil)

        mock.setRegisterBehavior(error: MockLaunchAtLoginError.permissionDenied, nextStatus: .notRegistered)
        controller.setLaunchAtLoginEnabled(true)
        #expect(controller.launchAtLoginError == "Operation not permitted")

        mock.setStatus(.enabled)
        controller.refreshLaunchAtLoginStatus()
        #expect(controller.launchAtLoginStatus == .enabled)
        #expect(controller.launchAtLoginError == nil)
    }

    @Test func openLoginItemsSettingsForwardsToProvider() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let mock = MockLaunchAtLoginProvider(initialStatus: .requiresApproval)
        let controller = AcidScopeAppController(
            userDefaults: defaults,
            autoStartControlServer: false,
            launchAtLoginProvider: mock
        )
        defer { controller.shutdown() }

        controller.openLoginItemsSettings()
        controller.openLoginItemsSettings()
        #expect(mock.openSettingsCount == 2)
    }

    @Test func refreshReflectsExternalStatusChange() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let mock = MockLaunchAtLoginProvider(initialStatus: .requiresApproval)
        let controller = AcidScopeAppController(
            userDefaults: defaults,
            autoStartControlServer: false,
            launchAtLoginProvider: mock
        )
        defer { controller.shutdown() }

        #expect(controller.launchAtLoginStatus == .requiresApproval)
        #expect(controller.isLaunchAtLoginEnabled == true)

        mock.setStatus(.enabled)
        controller.refreshLaunchAtLoginStatus()
        #expect(controller.launchAtLoginStatus == .enabled)
        #expect(controller.isLaunchAtLoginEnabled == true)

        mock.setStatus(.notRegistered)
        controller.refreshLaunchAtLoginStatus()
        #expect(controller.launchAtLoginStatus == .notRegistered)
        #expect(controller.isLaunchAtLoginEnabled == false)
    }
}
