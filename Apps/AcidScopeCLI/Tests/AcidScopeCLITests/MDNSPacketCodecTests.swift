import AcidScopeProtocol
import Foundation
import Testing
@testable import AcidScopeCLICore

struct MDNSPacketCodecTests {
    private func appendUInt16(_ value: UInt16, to data: inout Data) {
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    private func appendUInt32(_ value: UInt32, to data: inout Data) {
        data.append(UInt8((value >> 24) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    private func appendName(_ name: String, to data: inout Data) {
        for label in name.split(separator: ".") {
            let bytes = Array(label.utf8)
            data.append(UInt8(bytes.count))
            data.append(contentsOf: bytes)
        }
        data.append(0)
    }

    @Test func encodesPTRQueryPacket() throws {
        let query = MDNSPacketCodec.encodeQuery()
        let decoded = try #require(MDNSPacketCodec.decodeMessage(from: query))
        #expect(decoded.isResponse == false)
        #expect(decoded.answers.isEmpty)
        let bytes = Array(query)
        // Check header QDCOUNT == 1
        #expect(bytes[4] == 0 && bytes[5] == 1)
    }

    @Test func decodesCompressedResponseWithPTRSRVTXTAAndAAAA() throws {
        var packet = Data()
        // Header: id=0, flags=0x8400 (response+auth), qd=0, an=1, ns=0, ar=4
        appendUInt16(0, to: &packet)
        appendUInt16(0x8400, to: &packet)
        appendUInt16(0, to: &packet)
        appendUInt16(1, to: &packet)
        appendUInt16(0, to: &packet)
        appendUInt16(4, to: &packet)

        // Offset 12: Answer PTR _acidscope._tcp.local -> Studio Mac._acidscope._tcp.local
        let serviceOffset = packet.count
        appendName("_acidscope._tcp.local", to: &packet)
        appendUInt16(MDNSRecord.RecordType.ptr.rawValue, to: &packet)
        appendUInt16(0x0001, to: &packet)
        appendUInt32(120, to: &packet)
        let instanceName = "Studio Mac"
        let instanceOffset = packet.count + 2 // rdata starts here
        var ptrRdata = Data()
        ptrRdata.append(UInt8(instanceName.utf8.count))
        ptrRdata.append(contentsOf: instanceName.utf8)
        // Compression pointer back to _acidscope._tcp.local at serviceOffset
        appendUInt16(0xC000 | UInt16(serviceOffset), to: &ptrRdata)
        appendUInt16(UInt16(ptrRdata.count), to: &packet)
        packet.append(ptrRdata)

        // Additional 1: SRV for instance -> port 8765, target studio-mac.local
        appendUInt16(0xC000 | UInt16(instanceOffset), to: &packet)
        appendUInt16(MDNSRecord.RecordType.srv.rawValue, to: &packet)
        appendUInt16(0x8001, to: &packet)
        appendUInt32(120, to: &packet)
        let targetName = "studio-mac.local"
        let targetOffset = packet.count + 2 + 6
        var srvRdata = Data()
        appendUInt16(0, to: &srvRdata) // priority
        appendUInt16(0, to: &srvRdata) // weight
        appendUInt16(8765, to: &srvRdata) // port
        appendName(targetName, to: &srvRdata)
        appendUInt16(UInt16(srvRdata.count), to: &packet)
        packet.append(srvRdata)

        // Additional 2: TXT for instance
        appendUInt16(0xC000 | UInt16(instanceOffset), to: &packet)
        appendUInt16(MDNSRecord.RecordType.txt.rawValue, to: &packet)
        appendUInt16(0x8001, to: &packet)
        appendUInt32(120, to: &packet)
        let kvEntries = ["ver=1", "id=srv-123", "ws=/api/v1/ws", "auth=bearer"]
        var txtRdata = Data()
        for entry in kvEntries {
            txtRdata.append(UInt8(entry.utf8.count))
            txtRdata.append(contentsOf: entry.utf8)
        }
        appendUInt16(UInt16(txtRdata.count), to: &packet)
        packet.append(txtRdata)

        // Additional 3: A record for studio-mac.local -> 192.168.1.42
        appendUInt16(0xC000 | UInt16(targetOffset), to: &packet)
        appendUInt16(MDNSRecord.RecordType.a.rawValue, to: &packet)
        appendUInt16(0x8001, to: &packet)
        appendUInt32(120, to: &packet)
        appendUInt16(4, to: &packet)
        packet.append(contentsOf: [192, 168, 1, 42])

        // Additional 4: AAAA record for studio-mac.local -> 2001:db8::1
        appendUInt16(0xC000 | UInt16(targetOffset), to: &packet)
        appendUInt16(MDNSRecord.RecordType.aaaa.rawValue, to: &packet)
        appendUInt16(0x8001, to: &packet)
        appendUInt32(120, to: &packet)
        appendUInt16(16, to: &packet)
        packet.append(contentsOf: [0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1])

        let message = try #require(MDNSPacketCodec.decodeMessage(from: packet))
        #expect(message.isResponse == true)
        #expect(message.answers.count == 1)
        #expect(message.additionals.count == 4)

        let hosts = MDNSPacketCodec.extractHosts(from: [message])
        #expect(hosts.count == 1)
        let host = hosts[0]
        #expect(host.name == "Studio Mac")
        #expect(host.host == "192.168.1.42")
        #expect(host.port == 8765)
        #expect(host.serverId == "srv-123")
        #expect(host.apiVersion == 1)
        #expect(host.webSocketPath == "/api/v1/ws")
        #expect(host.authScheme == "bearer")
        #expect(host.addresses.contains("192.168.1.42"))
        #expect(host.addresses.contains("2001:db8:0:0:0:0:0:1"))
    }

    @Test func rejectsCyclicCompressionPointersSafely() {
        var packet = Data()
        appendUInt16(0, to: &packet)
        appendUInt16(0x8400, to: &packet)
        appendUInt16(0, to: &packet)
        appendUInt16(1, to: &packet)
        appendUInt16(0, to: &packet)
        appendUInt16(0, to: &packet)
        // Name pointer pointing to itself at offset 12
        appendUInt16(0xC00C, to: &packet)
        appendUInt16(12, to: &packet)
        appendUInt16(1, to: &packet)
        appendUInt32(120, to: &packet)
        appendUInt16(0, to: &packet)

        #expect(MDNSPacketCodec.decodeMessage(from: packet) == nil)
    }

    @Test func handlesDottedInstanceNamesLinkLocalFilteringAndUnresolvedHosts() throws {
        var packet = Data()
        // Header: id=0, flags=0x8400, qd=0, an=1, ns=0, ar=3
        appendUInt16(0, to: &packet)
        appendUInt16(0x8400, to: &packet)
        appendUInt16(0, to: &packet)
        appendUInt16(1, to: &packet)
        appendUInt16(0, to: &packet)
        appendUInt16(3, to: &packet)

        // PTR -> "Studio 2.0"._acidscope._tcp.local (single label with literal dot)
        let serviceOffset = packet.count
        appendName("_acidscope._tcp.local", to: &packet)
        appendUInt16(MDNSRecord.RecordType.ptr.rawValue, to: &packet)
        appendUInt16(0x0001, to: &packet)
        appendUInt32(120, to: &packet)
        let instanceLabel = "Studio 2.0"
        let instanceOffset = packet.count + 2
        var ptrRdata = Data()
        ptrRdata.append(UInt8(instanceLabel.utf8.count))
        ptrRdata.append(contentsOf: instanceLabel.utf8)
        appendUInt16(0xC000 | UInt16(serviceOffset), to: &ptrRdata)
        appendUInt16(UInt16(ptrRdata.count), to: &packet)
        packet.append(ptrRdata)

        // SRV -> studio2.local:8765
        appendUInt16(0xC000 | UInt16(instanceOffset), to: &packet)
        appendUInt16(MDNSRecord.RecordType.srv.rawValue, to: &packet)
        appendUInt16(0x8001, to: &packet)
        appendUInt32(120, to: &packet)
        let targetOffset = packet.count + 2 + 6
        var srvRdata = Data()
        appendUInt16(0, to: &srvRdata)
        appendUInt16(0, to: &srvRdata)
        appendUInt16(8765, to: &srvRdata)
        appendName("studio2.local", to: &srvRdata)
        appendUInt16(UInt16(srvRdata.count), to: &packet)
        packet.append(srvRdata)

        // Link-local A (169.254.1.2) — must be ignored
        appendUInt16(0xC000 | UInt16(targetOffset), to: &packet)
        appendUInt16(MDNSRecord.RecordType.a.rawValue, to: &packet)
        appendUInt16(0x8001, to: &packet)
        appendUInt32(120, to: &packet)
        appendUInt16(4, to: &packet)
        packet.append(contentsOf: [169, 254, 1, 2])

        // Link-local AAAA (fe80::1) — must be ignored
        appendUInt16(0xC000 | UInt16(targetOffset), to: &packet)
        appendUInt16(MDNSRecord.RecordType.aaaa.rawValue, to: &packet)
        appendUInt16(0x8001, to: &packet)
        appendUInt32(120, to: &packet)
        appendUInt16(16, to: &packet)
        packet.append(contentsOf: [0xfe, 0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1])

        let message = try #require(MDNSPacketCodec.decodeMessage(from: packet))
        // Follow-up query must encode "Studio 2.0" as a single label (escaped dot preserved).
        let unresolved = MDNSPacketCodec.unresolvedInstances(from: [])
        #expect(unresolved.isEmpty)
        let followUpQuery = MDNSPacketCodec.encodeQuery(
            serviceName: "Studio 2\\.0._acidscope._tcp.local.",
            recordType: MDNSRecord.RecordType.srv.rawValue
        )
        let decodedQueryBytes = Array(followUpQuery)
        // After 12-byte header, first label length must equal "Studio 2.0".utf8.count (10)
        #expect(decodedQueryBytes[12] == UInt8("Studio 2.0".utf8.count))

        // Link-local addresses must be excluded, leaving host falling back to hostname and listed in unresolvedHosts.
        let hosts = MDNSPacketCodec.extractHosts(from: [message])
        #expect(hosts.count == 1)
        #expect(hosts[0].name == "Studio 2.0")
        #expect(hosts[0].addresses.isEmpty)
        #expect(hosts[0].host == "studio2.local")
        #expect(MDNSPacketCodec.unresolvedHosts(from: [message]) == ["studio2.local"])
    }
}
