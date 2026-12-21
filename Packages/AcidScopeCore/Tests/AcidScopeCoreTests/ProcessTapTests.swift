import AcidScopeProtocol
import Foundation
import Testing
@testable import AcidScopeAudio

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
                #expect(manager.processTapSource.isRunning)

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
}
