import AcidScopeProtocol
import Foundation

public struct MDNSRecord: Equatable, Sendable {
    public enum RecordType: UInt16, Equatable, Sendable {
        case a = 1
        case ptr = 12
        case txt = 16
        case aaaa = 28
        case srv = 33
    }

    public let name: String
    public let type: UInt16
    public let recordClass: UInt16
    public let ttl: UInt32
    public let rdata: Data
    public let fullPacket: Data
    public let rdataOffset: Int

    public init(
        name: String,
        type: UInt16,
        recordClass: UInt16,
        ttl: UInt32,
        rdata: Data,
        fullPacket: Data,
        rdataOffset: Int
    ) {
        self.name = name
        self.type = type
        self.recordClass = recordClass
        self.ttl = ttl
        self.rdata = rdata
        self.fullPacket = fullPacket
        self.rdataOffset = rdataOffset
    }
}

public struct MDNSMessage: Equatable, Sendable {
    public let id: UInt16
    public let flags: UInt16
    public let answers: [MDNSRecord]
    public let authorities: [MDNSRecord]
    public let additionals: [MDNSRecord]

    public var isResponse: Bool { (flags & 0x8000) != 0 }
    public var allRecords: [MDNSRecord] { answers + authorities + additionals }
}

/// Pure-Swift RFC 1035 / RFC 6762 mDNS wire encoder & decoder for daemon-free Linux/Windows discovery.
public enum MDNSPacketCodec: Sendable {
    public static let multicastIPv4 = "224.0.0.251"
    public static let multicastPort: UInt16 = 5353
    public static let serviceFQDN = "\(AcidScopeBonjourConstants.serviceType).local."
    private static let maxCompressionHops = 32

    public static func encodeQuery(
        serviceName: String = serviceFQDN,
        recordType: UInt16 = MDNSRecord.RecordType.ptr.rawValue,
        transactionId: UInt16 = 0,
        unicastResponse: Bool = true
    ) -> Data {
        var packet = Data()
        packet.reserveCapacity(64)
        // Header (12 bytes): ID, Flags, QDCOUNT=1, ANCOUNT=0, NSCOUNT=0, ARCOUNT=0
        appendUInt16(transactionId, to: &packet)
        appendUInt16(0x0000, to: &packet)
        appendUInt16(1, to: &packet)
        appendUInt16(0, to: &packet)
        appendUInt16(0, to: &packet)
        appendUInt16(0, to: &packet)

        appendDNSName(serviceName, to: &packet)
        appendUInt16(recordType, to: &packet)
        let qclass: UInt16 = unicastResponse ? 0x8001 : 0x0001
        appendUInt16(qclass, to: &packet)
        return packet
    }

    public static func decodeMessage(from packet: Data) -> MDNSMessage? {
        let bytes = Array(packet)
        guard bytes.count >= 12 else { return nil }

        let id = readUInt16(bytes, at: 0)
        let flags = readUInt16(bytes, at: 2)
        let qdCount = Int(readUInt16(bytes, at: 4))
        let anCount = Int(readUInt16(bytes, at: 6))
        let nsCount = Int(readUInt16(bytes, at: 8))
        let arCount = Int(readUInt16(bytes, at: 10))

        var cursor = 12
        for _ in 0..<qdCount {
            guard let (_, nextOffset) = readDNSName(bytes, at: cursor) else { return nil }
            guard nextOffset + 4 <= bytes.count else { return nil }
            cursor = nextOffset + 4
        }

        func readRecords(count: Int) -> [MDNSRecord]? {
            var records: [MDNSRecord] = []
            records.reserveCapacity(min(count, 32))
            for _ in 0..<count {
                guard let (name, nextOffset) = readDNSName(bytes, at: cursor) else { return nil }
                guard nextOffset + 10 <= bytes.count else { return nil }
                let type = readUInt16(bytes, at: nextOffset)
                let recordClass = readUInt16(bytes, at: nextOffset + 2)
                let ttl = readUInt32(bytes, at: nextOffset + 4)
                let rdLength = Int(readUInt16(bytes, at: nextOffset + 8))
                let rdataOffset = nextOffset + 10
                guard rdataOffset + rdLength <= bytes.count else { return nil }
                let rdata = Data(bytes[rdataOffset..<(rdataOffset + rdLength)])
                records.append(MDNSRecord(
                    name: name,
                    type: type,
                    recordClass: recordClass,
                    ttl: ttl,
                    rdata: rdata,
                    fullPacket: packet,
                    rdataOffset: rdataOffset
                ))
                cursor = rdataOffset + rdLength
            }
            return records
        }

        guard let answers = readRecords(count: anCount),
              let authorities = readRecords(count: nsCount),
              let additionals = readRecords(count: arCount) else {
            return nil
        }

        return MDNSMessage(
            id: id,
            flags: flags,
            answers: answers,
            authorities: authorities,
            additionals: additionals
        )
    }

    public static func parsePTR(_ record: MDNSRecord) -> String? {
        guard record.type == MDNSRecord.RecordType.ptr.rawValue else { return nil }
        let bytes = Array(record.fullPacket)
        return readDNSName(bytes, at: record.rdataOffset)?.0
    }

    public static func parseSRV(_ record: MDNSRecord) -> (port: UInt16, target: String)? {
        guard record.type == MDNSRecord.RecordType.srv.rawValue else { return nil }
        let bytes = Array(record.fullPacket)
        guard record.rdataOffset + 6 <= bytes.count else { return nil }
        let port = readUInt16(bytes, at: record.rdataOffset + 4)
        guard let (target, _) = readDNSName(bytes, at: record.rdataOffset + 6) else { return nil }
        return (port, target)
    }

    public static func parseTXT(_ record: MDNSRecord) -> [String: String] {
        guard record.type == MDNSRecord.RecordType.txt.rawValue else { return [:] }
        let bytes = Array(record.rdata)
        var result: [String: String] = [:]
        var index = 0
        while index < bytes.count {
            let length = Int(bytes[index])
            index += 1
            guard index + length <= bytes.count else { break }
            let slice = bytes[index..<(index + length)]
            index += length
            guard let entry = String(bytes: slice, encoding: .utf8), !entry.isEmpty else { continue }
            if let eq = entry.firstIndex(of: "=") {
                let key = String(entry[..<eq])
                let value = String(entry[entry.index(after: eq)...])
                result[key] = value
            } else {
                result[entry] = ""
            }
        }
        return result
    }

    public static func parseIPv4(_ record: MDNSRecord) -> String? {
        guard record.type == MDNSRecord.RecordType.a.rawValue, record.rdata.count == 4 else { return nil }
        let b = Array(record.rdata)
        return "\(b[0]).\(b[1]).\(b[2]).\(b[3])"
    }

    public static func parseIPv6(_ record: MDNSRecord) -> String? {
        guard record.type == MDNSRecord.RecordType.aaaa.rawValue, record.rdata.count == 16 else { return nil }
        let b = Array(record.rdata)
        var groups: [String] = []
        groups.reserveCapacity(8)
        for i in stride(from: 0, to: 16, by: 2) {
            let value = (UInt16(b[i]) << 8) | UInt16(b[i + 1])
            groups.append(String(value, radix: 16))
        }
        return groups.joined(separator: ":")
    }

    /// Correlates PTR, SRV, TXT, A, and AAAA records across one or more mDNS messages into discovered hosts.
    public static func extractHosts(
        from messages: [MDNSMessage],
        serviceType: String = AcidScopeBonjourConstants.serviceType
    ) -> [DiscoveredAcidScopeHost] {
        let normalizedServiceSuffix = ".\(serviceType.lowercased()).local"
        var instances: Set<String> = []
        var srvByInstance: [String: (port: UInt16, target: String)] = [:]
        var txtByInstance: [String: [String: String]] = [:]
        var ipv4ByHost: [String: [String]] = [:]
        var ipv6ByHost: [String: [String]] = [:]

        for message in messages {
            for record in message.allRecords where record.ttl > 0 {
                let lowerName = stripTrailingDot(record.name).lowercased()
                switch record.type {
                case MDNSRecord.RecordType.ptr.rawValue:
                    if lowerName == "\(serviceType.lowercased()).local",
                       let target = parsePTR(record) {
                        instances.insert(stripTrailingDot(target))
                    }
                case MDNSRecord.RecordType.srv.rawValue:
                    if let srv = parseSRV(record) {
                        srvByInstance[lowerName] = (srv.port, stripTrailingDot(srv.target))
                        if lowerName.hasSuffix(normalizedServiceSuffix) {
                            instances.insert(stripTrailingDot(record.name))
                        }
                    }
                case MDNSRecord.RecordType.txt.rawValue:
                    let txt = parseTXT(record)
                    if !txt.isEmpty {
                        txtByInstance[lowerName] = txt
                    }
                case MDNSRecord.RecordType.a.rawValue:
                    if let ip = parseIPv4(record), !isLinkLocal(ip) {
                        var list = ipv4ByHost[lowerName, default: []]
                        if !list.contains(ip) { list.append(ip) }
                        ipv4ByHost[lowerName] = list
                    }
                case MDNSRecord.RecordType.aaaa.rawValue:
                    if let ip = parseIPv6(record), !isLinkLocal(ip) {
                        var list = ipv6ByHost[lowerName, default: []]
                        if !list.contains(ip) { list.append(ip) }
                        ipv6ByHost[lowerName] = list
                    }
                default:
                    break
                }
            }
        }

        var results: [DiscoveredAcidScopeHost] = []
        var seenKeys: Set<String> = []

        for instance in instances.sorted() {
            let lowerInstance = instance.lowercased()
            guard let srv = srvByInstance[lowerInstance], srv.port > 0 else { continue }
            let targetLower = srv.target.lowercased()
            let v4 = ipv4ByHost[targetLower] ?? []
            let v6 = ipv6ByHost[targetLower] ?? []
            let addresses = v4 + v6
            let preferredHost = v4.first ?? v6.first ?? unescapeDNSName(srv.target)
            let txt = txtByInstance[lowerInstance] ?? [:]

            let displayName: String
            if let range = instance.range(of: ".\(serviceType).local", options: [.caseInsensitive, .anchored, .backwards]) {
                displayName = unescapeDNSName(String(instance[..<range.lowerBound]))
            } else {
                displayName = unescapeDNSName(instance)
            }

            let serverId = txt[AcidScopeBonjourConstants.TXTRecordKey.serverId]
            let apiVersion = txt[AcidScopeBonjourConstants.TXTRecordKey.version].flatMap(Int.init)
            let wsPath = txt[AcidScopeBonjourConstants.TXTRecordKey.webSocketPath] ?? AcidScopeBonjourConstants.webSocketPath
            let authScheme = txt[AcidScopeBonjourConstants.TXTRecordKey.auth]

            let dedupKey = serverId.map { "id:\($0)" } ?? "host:\(preferredHost):\(srv.port):\(displayName)"
            if seenKeys.insert(dedupKey).inserted {
                results.append(DiscoveredAcidScopeHost(
                    name: displayName,
                    host: preferredHost,
                    port: srv.port,
                    serverId: serverId,
                    apiVersion: apiVersion,
                    webSocketPath: wsPath,
                    authScheme: authScheme,
                    addresses: addresses
                ))
            }
        }

        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Returns PTR instance names that do not yet have a corresponding SRV record.
    public static func unresolvedInstances(
        from messages: [MDNSMessage],
        serviceType: String = AcidScopeBonjourConstants.serviceType
    ) -> [String] {
        var instances: Set<String> = []
        var resolvedSRV: Set<String> = []
        for message in messages {
            for record in message.allRecords where record.ttl > 0 {
                let lowerName = stripTrailingDot(record.name).lowercased()
                if record.type == MDNSRecord.RecordType.ptr.rawValue,
                   lowerName == "\(serviceType.lowercased()).local",
                   let target = parsePTR(record) {
                    instances.insert(stripTrailingDot(target))
                } else if record.type == MDNSRecord.RecordType.srv.rawValue {
                    resolvedSRV.insert(lowerName)
                }
            }
        }
        return instances.filter { !resolvedSRV.contains($0.lowercased()) }.sorted()
    }

    /// Returns SRV target hostnames that do not yet have any non-link-local A or AAAA record.
    public static func unresolvedHosts(
        from messages: [MDNSMessage],
        serviceType: String = AcidScopeBonjourConstants.serviceType
    ) -> [String] {
        let normalizedServiceSuffix = ".\(serviceType.lowercased()).local"
        var targetByLower: [String: String] = [:]
        var resolvedHosts: Set<String> = []
        for message in messages {
            for record in message.allRecords where record.ttl > 0 {
                let lowerName = stripTrailingDot(record.name).lowercased()
                switch record.type {
                case MDNSRecord.RecordType.srv.rawValue:
                    if lowerName.hasSuffix(normalizedServiceSuffix),
                       let srv = parseSRV(record), srv.port > 0 {
                        let target = stripTrailingDot(srv.target)
                        if !target.isEmpty {
                            targetByLower[target.lowercased()] = target
                        }
                    }
                case MDNSRecord.RecordType.a.rawValue:
                    if let ip = parseIPv4(record), !isLinkLocal(ip) {
                        resolvedHosts.insert(lowerName)
                    }
                case MDNSRecord.RecordType.aaaa.rawValue:
                    if let ip = parseIPv6(record), !isLinkLocal(ip) {
                        resolvedHosts.insert(lowerName)
                    }
                default:
                    break
                }
            }
        }
        return targetByLower
            .filter { !resolvedHosts.contains($0.key) }
            .map(\.value)
            .sorted()
    }

    private static func isLinkLocal(_ ip: String) -> Bool {
        let lower = ip.lowercased()
        return lower.hasPrefix("169.254.") || lower.hasPrefix("fe80:")
    }

    private static func stripTrailingDot(_ value: String) -> String {
        guard value.hasSuffix(".") else { return value }
        var backslashes = 0
        var idx = value.index(before: value.endIndex)
        while idx > value.startIndex {
            idx = value.index(before: idx)
            if value[idx] == "\\" {
                backslashes += 1
            } else {
                break
            }
        }
        return (backslashes % 2 == 0) ? String(value.dropLast()) : value
    }

    private static func escapeDNSLabel(_ label: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(label.count)
        for char in label {
            if char == "\\" || char == "." {
                escaped.append("\\")
            }
            escaped.append(char)
        }
        return escaped
    }

    private static func unescapeDNSName(_ name: String) -> String {
        var result = ""
        result.reserveCapacity(name.count)
        var escaping = false
        for char in name {
            if escaping {
                result.append(char)
                escaping = false
            } else if char == "\\" {
                escaping = true
            } else {
                result.append(char)
            }
        }
        if escaping {
            result.append("\\")
        }
        return result
    }

    private static func splitDNSLabels(_ name: String) -> [String] {
        let trimmed = stripTrailingDot(name)
        guard !trimmed.isEmpty else { return [] }
        var labels: [String] = []
        var current = ""
        var escaping = false
        for char in trimmed {
            if escaping {
                current.append(char)
                escaping = false
            } else if char == "\\" {
                escaping = true
            } else if char == "." {
                if !current.isEmpty {
                    labels.append(current)
                    current = ""
                }
            } else {
                current.append(char)
            }
        }
        if escaping {
            current.append("\\")
        }
        if !current.isEmpty {
            labels.append(current)
        }
        return labels
    }

    private static func appendDNSName(_ name: String, to data: inout Data) {
        for label in splitDNSLabels(name) {
            let utf8 = Array(label.utf8)
            guard utf8.count <= 63 else { continue }
            data.append(UInt8(utf8.count))
            data.append(contentsOf: utf8)
        }
        data.append(0)
    }

    private static func readDNSName(_ bytes: [UInt8], at startOffset: Int) -> (String, Int)? {
        var labels: [String] = []
        var offset = startOffset
        var endOffset = startOffset
        var jumped = false
        var hops = 0

        while true {
            guard offset < bytes.count else { return nil }
            let length = bytes[offset]
            if length == 0 {
                if !jumped { endOffset = offset + 1 }
                break
            }
            if (length & 0xC0) == 0xC0 {
                guard offset + 1 < bytes.count else { return nil }
                hops += 1
                guard hops <= maxCompressionHops else { return nil }
                if !jumped {
                    endOffset = offset + 2
                    jumped = true
                }
                let pointer = (Int(length & 0x3F) << 8) | Int(bytes[offset + 1])
                guard pointer < bytes.count else { return nil }
                offset = pointer
                continue
            }
            if (length & 0xC0) != 0 {
                // Reserved label type
                return nil
            }
            let len = Int(length)
            guard offset + 1 + len <= bytes.count else { return nil }
            let slice = bytes[(offset + 1)..<(offset + 1 + len)]
            guard let label = String(bytes: slice, encoding: .utf8) else { return nil }
            labels.append(escapeDNSLabel(label))
            offset += 1 + len
            if !jumped { endOffset = offset }
        }

        return (labels.joined(separator: "."), endOffset)
    }

    private static func appendUInt16(_ value: UInt16, to data: inout Data) {
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    private static func readUInt16(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
    }

    private static func readUInt32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }
}
