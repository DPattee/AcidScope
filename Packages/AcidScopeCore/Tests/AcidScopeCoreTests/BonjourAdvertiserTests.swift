import AcidScopeProtocol
import dnssd
import Foundation
import Synchronization
import Testing
@testable import AcidScopeControl

struct BonjourAdvertiserTests {
    @Test func rejectsPortZeroAndStartsStopsCleanly() throws {
        let advertiser = BonjourAdvertiser()
        #expect(throws: BonjourAdvertiserError.self) {
            try advertiser.start(name: "AcidScope Test", port: 0, serverId: "test-server-id")
        }

        let uniqueName = "AcidScope-UnitTest-\(UUID().uuidString.prefix(8))"
        try advertiser.start(name: uniqueName, port: 48765, serverId: "test-server-id")
        #expect(advertiser.isAdvertising == true)
        #expect(advertiser.registeredName == uniqueName)

        advertiser.stop()
        #expect(advertiser.isAdvertising == false)
    }

    @Test func advertisesDiscoverableServiceWithExactPortAndTXTRecord() throws {
        let advertiser = BonjourAdvertiser()
        let uniqueName = "AcidScope-Live-\(UUID().uuidString.prefix(8))"
        let expectedPort: UInt16 = 48777
        let expectedServerId = "srv-\(UUID().uuidString.prefix(8))"

        try advertiser.start(name: uniqueName, port: expectedPort, serverId: expectedServerId)
        defer { advertiser.stop() }

        final class ResolveState: @unchecked Sendable {
            let semaphore = DispatchSemaphore(value: 0)
            let targetName: String
            var resolveRef: DNSServiceRef?
            var foundPort: UInt16?
            var foundTXT: [String: String] = [:]
            var resolved = false

            init(targetName: String) {
                self.targetName = targetName
            }
        }

        let state = ResolveState(targetName: uniqueName)
        let queue = DispatchQueue(label: "com.acidscope.tests.bonjour.browse")

        var browseRef: DNSServiceRef?
        let browseErr = DNSServiceBrowse(
            &browseRef,
            0,
            0,
            AcidScopeBonjourConstants.serviceType,
            "local.",
            { _, flags, ifaceIndex, errorCode, serviceNamePtr, regtypePtr, replyDomainPtr, context in
                guard errorCode == kDNSServiceErr_NoError,
                      (flags & kDNSServiceFlagsAdd) != 0,
                      let context,
                      let serviceNamePtr,
                      let regtypePtr,
                      let replyDomainPtr else { return }
                let state = Unmanaged<ResolveState>.fromOpaque(context).takeUnretainedValue()
                let serviceName = String(cString: serviceNamePtr)
                guard serviceName == state.targetName, !state.resolved else { return }

                var rRef: DNSServiceRef?
                let err = DNSServiceResolve(
                    &rRef,
                    0,
                    ifaceIndex,
                    serviceNamePtr,
                    regtypePtr,
                    replyDomainPtr,
                    { _, _, _, errorCode, _, _, portBigEndian, txtLen, txtRecord, context in
                        guard errorCode == kDNSServiceErr_NoError, let context else { return }
                        let state = Unmanaged<ResolveState>.fromOpaque(context).takeUnretainedValue()
                        guard !state.resolved else { return }
                        state.foundPort = UInt16(bigEndian: portBigEndian)

                        if let txtRecord, txtLen > 0 {
                            var parsed: [String: String] = [:]
                            let count = TXTRecordGetCount(txtLen, txtRecord)
                            for idx in 0..<count {
                                var keyBuf = [CChar](repeating: 0, count: 256)
                                var valLen: UInt8 = 0
                                var valPtr: UnsafeRawPointer?
                                if TXTRecordGetItemAtIndex(txtLen, txtRecord, idx, UInt16(keyBuf.count), &keyBuf, &valLen, &valPtr) == kDNSServiceErr_NoError {
                                    let key = String(decoding: keyBuf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
                                    if let valPtr, valLen > 0 {
                                        let bytes = UnsafeRawBufferPointer(start: valPtr, count: Int(valLen))
                                        parsed[key] = String(decoding: bytes, as: UTF8.self)
                                    } else {
                                        parsed[key] = ""
                                    }
                                }
                            }
                            state.foundTXT = parsed
                        }
                        state.resolved = true
                        state.semaphore.signal()
                    },
                    context
                )
                if err == kDNSServiceErr_NoError, let rRef {
                    state.resolveRef = rRef
                    DNSServiceSetDispatchQueue(rRef, DispatchQueue.global(qos: .userInitiated))
                }
            },
            Unmanaged.passUnretained(state).toOpaque()
        )
        #expect(browseErr == kDNSServiceErr_NoError)
        if let browseRef {
            DNSServiceSetDispatchQueue(browseRef, queue)
        }
        defer {
            queue.sync {
                if let rRef = state.resolveRef {
                    DNSServiceRefDeallocate(rRef)
                    state.resolveRef = nil
                }
                if let browseRef {
                    DNSServiceRefDeallocate(browseRef)
                }
            }
        }

        let waitResult = state.semaphore.wait(timeout: .now() + 5.0)
        #expect(waitResult == .success)
        #expect(state.foundPort == expectedPort)
        #expect(state.foundTXT[AcidScopeBonjourConstants.TXTRecordKey.version] == String(AcidScopeBonjourConstants.apiVersion))
        #expect(state.foundTXT[AcidScopeBonjourConstants.TXTRecordKey.serverId] == expectedServerId)
        #expect(state.foundTXT[AcidScopeBonjourConstants.TXTRecordKey.webSocketPath] == AcidScopeBonjourConstants.webSocketPath)
        #expect(state.foundTXT[AcidScopeBonjourConstants.TXTRecordKey.auth] == AcidScopeBonjourConstants.authScheme)
    }

    @Test func lanIPv4ResolverReturnsValidIPv4String() {
        let ip = LocalNetworkAddressResolver.primaryLANIPv4()
        let parts = ip.split(separator: ".")
        #expect(parts.count == 4)
        #expect(parts.allSatisfy { Int($0) != nil })
    }
}
