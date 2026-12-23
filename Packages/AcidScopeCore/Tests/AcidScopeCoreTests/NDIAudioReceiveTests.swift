import AcidScopeProtocol
import Foundation
import Testing
@testable import AcidScopeAudio

struct NDIAudioReceiveTests {
    @Test func discoveryServiceStartsRefreshesAndStopsCleanly() async {
        let discovery = NDIDiscoveryService()
        #expect(!discovery.isRunning)

        discovery.start()
        #expect(discovery.isRunning)

        discovery.refreshNow()
        try? await Task.sleep(for: .milliseconds(250))

        // Idempotent second start
        discovery.start()
        #expect(discovery.isRunning)

        discovery.stop()
        #expect(!discovery.isRunning)
    }

    @Test func audioReceiveSourceRejectsEmptyNameAndTransitionsToDisconnectedOnStop() throws {
        let ring = LockFreeAudioRingBuffer(capacityFrames: 4_096)
        let receiver = NDIAudioReceiveSource(ringBuffer: ring)

        #expect(throws: NDIAudioReceiveError.invalidSourceName) {
            try receiver.start(sourceName: "   ")
        }
        #expect(!receiver.isRunning)
        #expect(receiver.connectionState == .disconnected)

        try receiver.start(sourceName: "NonExistent-Test-Source")
        #expect(receiver.isRunning)
        #expect(receiver.connectionState == .connecting || receiver.connectionState == .reconnecting)

        receiver.stop()
        #expect(!receiver.isRunning)
        #expect(receiver.connectionState == .disconnected)
    }

    @Test func audioEngineManagerManagesNDIDiscoveryAndSourceSelectionTeardown() throws {
        let manager = AudioEngineManager()
        manager.startNDIDiscovery()
        defer {
            manager.stopAll()
            manager.stopNDIDiscovery()
        }

        let selected = try manager.selectNDISource(name: "Test NDI Feed", channelOffset: 2)
        #expect(selected.type == .ndi)
        #expect(selected.identifier == "Test NDI Feed")
        #expect(selected.displayName == "Test NDI Feed")
        #expect(selected.channelOffset == 2)
        #expect(selected.ndiConnectionState == .connecting)
        #expect(manager.ndiAudioSource.isRunning)

        manager.stopAll()
        #expect(!manager.ndiAudioSource.isRunning)
        #expect(manager.activeSource.displayName == "Stopped")
    }

    @Test func discoveryServiceUpdatesConfigurationWhileStoppedAndRunning() async {
        let manager = AudioEngineManager()
        defer {
            manager.stopAll()
            manager.stopNDIDiscovery()
        }

        // Update while stopped
        manager.updateNDIDiscovery(groups: "studio-a", extraIPs: "192.168.1.50")
        #expect(!manager.ndiDiscovery.isRunning)

        // Start with configured groups/extraIPs
        manager.startNDIDiscovery()
        #expect(manager.ndiDiscovery.isRunning)

        try? await Task.sleep(for: .milliseconds(150))

        // Reconfigure while running triggers clean restart without crashing
        manager.ndiDiscovery.updateConfiguration(groups: "studio-b", extraIPs: "10.0.0.12")
        #expect(manager.ndiDiscovery.isRunning)

        // No-op identical update keeps service running
        manager.ndiDiscovery.updateConfiguration(groups: "studio-b", extraIPs: "10.0.0.12")
        #expect(manager.ndiDiscovery.isRunning)

        // Clearing back to nil succeeds cleanly
        manager.updateNDIDiscovery(groups: nil, extraIPs: nil)
        #expect(manager.ndiDiscovery.isRunning)

        manager.stopNDIDiscovery()
        #expect(!manager.ndiDiscovery.isRunning)
    }
}
