import AcidScopeProtocol
import Foundation
import Synchronization
import Testing
@testable import AcidScopeAudio

private final class MockSystemAudioCaptureProvider: SystemAudioCaptureProvider, @unchecked Sendable {
    struct State: Sendable {
        var isRunning: Bool = false
        var activeSampleRate: Double = 48_000.0
        var permissionStatus: AudioPermissionStatus = .unknown
        var runningApps: [RunningAudioApp] = [
            RunningAudioApp(pid: 1234, bundleId: "com.example.player", name: "Example Player")
        ]
        var shouldThrowOnStart: Bool = false
        var startSystemCount: Int = 0
        var startAppCount: Int = 0
        var stopCount: Int = 0
    }

    let stateBox = Mutex<State>(State())
    private let callbacksBox = Mutex<(
        apps: (@Sendable ([RunningAudioApp]) -> Void)?,
        perm: (@Sendable (AudioPermissionStatus) -> Void)?,
        exit: (@Sendable (String) -> Void)?,
        sr: (@Sendable (Double) -> Void)?
    )>((nil, nil, nil, nil))

    var isAvailable: Bool { true }
    var isRunning: Bool { stateBox.withLock { $0.isRunning } }
    var activeSampleRate: Double { stateBox.withLock { $0.activeSampleRate } }
    var currentPermissionStatus: AudioPermissionStatus { stateBox.withLock { $0.permissionStatus } }
    var permissionStatus: AudioPermissionStatus { get async { currentPermissionStatus } }

    var onRunningAppsChanged: (@Sendable ([RunningAudioApp]) -> Void)? {
        get { callbacksBox.withLock { $0.apps } }
        set { callbacksBox.withLock { $0.apps = newValue } }
    }
    var onPermissionStatusChanged: (@Sendable (AudioPermissionStatus) -> Void)? {
        get { callbacksBox.withLock { $0.perm } }
        set { callbacksBox.withLock { $0.perm = newValue } }
    }
    var onTargetProcessExited: (@Sendable (String) -> Void)? {
        get { callbacksBox.withLock { $0.exit } }
        set { callbacksBox.withLock { $0.exit = newValue } }
    }
    var onSampleRateChanged: (@Sendable (Double) -> Void)? {
        get { callbacksBox.withLock { $0.sr } }
        set { callbacksBox.withLock { $0.sr = newValue } }
    }

    func enumerateRunningAudioApps() -> [RunningAudioApp] {
        stateBox.withLock { $0.runningApps }
    }

    func listRunningAudioApps() async -> [RunningAudioApp] {
        enumerateRunningAudioApps()
    }

    func startSystemTapSync() throws {
        try stateBox.withLock { state in
            if state.shouldThrowOnStart {
                throw ProcessTapError.osStatus("mock", -1)
            }
            state.startSystemCount += 1
            state.isRunning = true
        }
    }

    func startAppTapSync(bundleIdOrPid: String) throws {
        try stateBox.withLock { state in
            if state.shouldThrowOnStart {
                throw ProcessTapError.processNotFound(bundleIdOrPid)
            }
            state.startAppCount += 1
            state.isRunning = true
        }
    }

    func stopSync() {
        stateBox.withLock { state in
            state.stopCount += 1
            state.isRunning = false
        }
    }

    func startSystemTap() async throws { try startSystemTapSync() }
    func startAppTap(bundleIdOrPid: String) async throws { try startAppTapSync(bundleIdOrPid: bundleIdOrPid) }
    func stop() async { stopSync() }

    func simulateSampleRateChange(_ newRate: Double) {
        stateBox.withLock { $0.activeSampleRate = newRate }
        let cb = callbacksBox.withLock { $0.sr }
        cb?(newRate)
    }

    func simulateTargetExit(_ appName: String) {
        stopSync()
        let cb = callbacksBox.withLock { $0.exit }
        cb?(appName)
    }
}

@Suite(.serialized)
struct ProcessTapTests {
    @Test func runningAudioAppsEnumerationExcludesSelf() {
        let selfPID = getpid()
        let apps = ProcessTapSource.enumerateRunningAudioApps()
        #expect(!apps.contains { $0.pid == selfPID })
        print("Enumerated \(apps.count) running audio apps (excluding self PID \(selfPID))")
    }

    @Test func processTapLifecycleAndSwitchingLeakZeroHALDevices() throws {
        // Baseline check
        let baseline = ProcessTapSource.listAcidScopeAggregateDeviceUIDs()
        #expect(baseline.isEmpty, "Unexpected pre-existing AcidScope aggregate devices: \(baseline)")

        let manager = AudioEngineManager()
        defer { manager.stopAll() }

        // Repeatedly start/stop system tap and switch between tap & input device
        for cycle in 0..<5 {
            do {
                let source = try manager.selectSystemTap()
                #expect(source.type == .systemTap)
                #expect(manager.systemAudioProvider.isRunning)

                let activeAggs = ProcessTapSource.listAcidScopeAggregateDeviceUIDs()
                print("Cycle \(cycle): active AcidScope aggregate devices = \(activeAggs.count)")
                #expect(activeAggs.count <= 1)
            } catch {
                // On headless CI / denied TCC environments, verify no partial leak occurred
                print("Cycle \(cycle): selectSystemTap error (checking zero leaks): \(error)")
            }

            manager.stopAll()
            // coreaudiod removes destroyed private aggregate devices from the HAL cache asynchronously (~5-50ms)
            var afterStop = ProcessTapSource.listAcidScopeAggregateDeviceUIDs()
            let deadline = Date().addingTimeInterval(0.5)
            while !afterStop.isEmpty && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.01)
                afterStop = ProcessTapSource.listAcidScopeAggregateDeviceUIDs()
            }
            #expect(afterStop.isEmpty, "Leaked HAL aggregate devices after stopAll(): \(afterStop)")

            // Switch to input device if available, then back
            if let defDevice = manager.availableInputDevices().first(where: { $0.isDefault }) {
                _ = try? manager.selectInputDevice(uid: defDevice.uid)
                let afterInputSwitch = ProcessTapSource.listAcidScopeAggregateDeviceUIDs()
                #expect(afterInputSwitch.isEmpty, "Leaked HAL aggregate devices after switching to input: \(afterInputSwitch)")
            }
        }

        manager.stopAll()
        #expect(ProcessTapSource.listAcidScopeAggregateDeviceUIDs().isEmpty)
    }

    @Test func audioEngineManagerUsesSystemAudioCaptureProviderProtocol() throws {
        let mock = MockSystemAudioCaptureProvider()
        let manager = AudioEngineManager(systemAudioProvider: mock)

        let exitedAppBox = Mutex<String?>(nil)
        let sampleRateBox = Mutex<Double?>(nil)
        manager.onTargetProcessExited = { app in exitedAppBox.withLock { $0 = app } }
        manager.onSampleRateChanged = { sr in sampleRateBox.withLock { $0 = sr } }

        // Select system tap via protocol
        let sysSource = try manager.selectSystemTap()
        #expect(sysSource.type == .systemTap)
        #expect(mock.isRunning)

        // Sample rate change propagates to activeSource and callback
        mock.simulateSampleRateChange(44_100.0)
        #expect(manager.activeSource.sampleRate == 44_100.0)
        #expect(sampleRateBox.withLock { $0 } == 44_100.0)

        // Select app tap via protocol and resolve name from enumerateRunningAudioApps()
        let appSource = try manager.selectAppTap(bundleIdOrPid: "com.example.player")
        #expect(appSource.type == .appTap)
        #expect(appSource.displayName == "Example Player")
        #expect(appSource.sampleRate == 44_100.0)

        // Target exit resets activeSource to Stopped and fires callback
        mock.simulateTargetExit("Example Player")
        #expect(manager.activeSource.displayName == "Stopped")
        #expect(exitedAppBox.withLock { $0 } == "Example Player")

        // Failure rolls activeSource back to Stopped
        _ = try manager.selectSystemTap()
        mock.stateBox.withLock { $0.shouldThrowOnStart = true }
        do {
            _ = try manager.selectAppTap(bundleIdOrPid: "com.missing.app")
            Issue.record("Expected selectAppTap to throw")
        } catch {
            #expect(manager.activeSource.displayName == "Stopped")
            #expect(!mock.isRunning)
        }
    }
}
