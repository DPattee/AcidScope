import AcidScopeProtocol
import Foundation

public protocol AcidScopeDiscovering: Sendable {
    func discover(timeout: TimeInterval) async throws -> [DiscoveredAcidScopeHost]
}

public enum AcidScopeDiscoveryFactory: Sendable {
    public static func makeDefault() -> any AcidScopeDiscovering {
        #if canImport(Darwin)
        return BonjourAcidScopeDiscoverer()
        #else
        return MDNSAcidScopeDiscoverer()
        #endif
    }
}

#if canImport(Darwin)
import Darwin
import dnssd
import Network

/// Native macOS Bonjour discoverer using `NWBrowser` for `_acidscope._tcp` browsing
/// and `dnssd` (`DNSServiceResolve` + `DNSServiceGetAddrInfo`) for host/port/IP resolution.
public final class BonjourAcidScopeDiscoverer: AcidScopeDiscovering, @unchecked Sendable {
    private struct ServiceEntry: Sendable {
        let name: String
        let type: String
        let domain: String
        let txt: [String: String]
    }

    public init() {}

    public func discover(timeout: TimeInterval = 2.0) async throws -> [DiscoveredAcidScopeHost] {
        let clampedTimeout = max(0.25, min(timeout, 30.0))
        let entries = await browseServices(timeout: clampedTimeout)
        if entries.isEmpty {
            return []
        }

        let resolveBudget = max(0.5, min(clampedTimeout, 2.0))
        var resolved: [DiscoveredAcidScopeHost] = []
        var seen: Set<String> = []

        await withTaskGroup(of: DiscoveredAcidScopeHost?.self) { group in
            for entry in entries {
                group.addTask {
                    await Self.resolve(entry: entry, timeout: resolveBudget)
                }
            }
            for await host in group {
                guard let host else { continue }
                let key = host.serverId.map { "id:\($0)" } ?? "host:\(host.host):\(host.port):\(host.name)"
                if seen.insert(key).inserted {
                    resolved.append(host)
                }
            }
        }

        return resolved.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func browseServices(timeout: TimeInterval) async -> [ServiceEntry] {
        let queue = DispatchQueue(label: "com.acidscope.cli.bonjour-browse")
        let parameters = NWParameters()
        parameters.includePeerToPeer = true
        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(
            type: AcidScopeBonjourConstants.serviceType,
            domain: "local."
        )
        let browser = NWBrowser(for: descriptor, using: parameters)
        final class EntryStore: @unchecked Sendable {
            private let lock = NSLock()
            private var entries: [String: ServiceEntry] = [:]

            func set(_ key: String, entry: ServiceEntry) {
                lock.lock()
                entries[key] = entry
                lock.unlock()
            }

            func values() -> [ServiceEntry] {
                lock.lock()
                let copy = Array(entries.values)
                lock.unlock()
                return copy
            }
        }

        let store = EntryStore()

        browser.browseResultsChangedHandler = { results, _ in
            for result in results {
                guard case let .service(name, type, domain, _) = result.endpoint else { continue }
                var txt: [String: String] = [:]
                if case let .bonjour(record) = result.metadata {
                    for (key, value) in record.dictionary {
                        txt[key] = value
                    }
                }
                store.set(
                    "\(name)|\(type)|\(domain)",
                    entry: ServiceEntry(
                        name: name,
                        type: type,
                        domain: domain,
                        txt: txt
                    )
                )
            }
        }

        browser.start(queue: queue)
        let nanos = UInt64(timeout * 1_000_000_000)
        try? await Task.sleep(nanoseconds: nanos)
        browser.cancel()

        return store.values()
    }

    private static func resolve(entry: ServiceEntry, timeout: TimeInterval) async -> DiscoveredAcidScopeHost? {
        guard let (hostTarget, port, resolvedTXT) = await resolveSRVAndTXT(entry: entry, timeout: timeout) else {
            return nil
        }

        var mergedTXT = entry.txt
        for (k, v) in resolvedTXT {
            mergedTXT[k] = v
        }

        let addresses = await resolveAddresses(hostname: hostTarget, timeout: min(timeout, 1.0))
        let trimmedTarget = hostTarget.hasSuffix(".") ? String(hostTarget.dropLast()) : hostTarget
        let preferredHost = addresses.first(where: { !$0.contains(":") }) ?? addresses.first ?? trimmedTarget

        return DiscoveredAcidScopeHost(
            name: entry.name,
            host: preferredHost,
            port: port,
            serverId: mergedTXT[AcidScopeBonjourConstants.TXTRecordKey.serverId],
            apiVersion: mergedTXT[AcidScopeBonjourConstants.TXTRecordKey.version].flatMap(Int.init),
            webSocketPath: mergedTXT[AcidScopeBonjourConstants.TXTRecordKey.webSocketPath] ?? AcidScopeBonjourConstants.webSocketPath,
            authScheme: mergedTXT[AcidScopeBonjourConstants.TXTRecordKey.auth],
            addresses: addresses
        )
    }

    private static func resolveSRVAndTXT(
        entry: ServiceEntry,
        timeout: TimeInterval
    ) async -> (String, UInt16, [String: String])? {
        final class ResolveBox: @unchecked Sendable {
            let lock = NSLock()
            var finished = false
            var continuation: CheckedContinuation<(String, UInt16, [String: String])?, Never>?
            var serviceRef: DNSServiceRef?

            func finish(_ value: (String, UInt16, [String: String])?) {
                lock.lock()
                if finished {
                    lock.unlock()
                    return
                }
                finished = true
                let cont = continuation
                continuation = nil
                let ref = serviceRef
                serviceRef = nil
                lock.unlock()
                if let ref {
                    DNSServiceRefDeallocate(ref)
                }
                cont?.resume(returning: value)
            }
        }

        let box = ResolveBox()
        let queue = DispatchQueue(label: "com.acidscope.cli.bonjour-resolve")

        return await withCheckedContinuation { continuation in
            box.lock.lock()
            box.continuation = continuation
            box.lock.unlock()

            let context = Unmanaged.passUnretained(box).toOpaque()
            var ref: DNSServiceRef?
            let err = DNSServiceResolve(
                &ref,
                0,
                0,
                entry.name,
                entry.type,
                entry.domain,
                { _, _, _, errorCode, _, hostTarget, portNet, txtLen, txtRecord, context in
                    guard let context else { return }
                    let resolveBox = Unmanaged<ResolveBox>.fromOpaque(context).takeUnretainedValue()
                    guard errorCode == kDNSServiceErr_NoError, let hostTarget else {
                        resolveBox.finish(nil)
                        return
                    }
                    let host = String(cString: hostTarget)
                    let port = UInt16(bigEndian: portNet)
                    var txt: [String: String] = [:]
                    if let txtRecord, txtLen > 0 {
                        let data = Data(bytes: txtRecord, count: Int(txtLen))
                        let fakeRecord = MDNSRecord(
                            name: host,
                            type: MDNSRecord.RecordType.txt.rawValue,
                            recordClass: 1,
                            ttl: 120,
                            rdata: data,
                            fullPacket: data,
                            rdataOffset: 0
                        )
                        txt = MDNSPacketCodec.parseTXT(fakeRecord)
                    }
                    resolveBox.finish((host, port, txt))
                },
                context
            )

            guard err == kDNSServiceErr_NoError, let ref else {
                box.finish(nil)
                return
            }
            box.lock.lock()
            if box.finished {
                box.lock.unlock()
                DNSServiceRefDeallocate(ref)
                return
            }
            box.serviceRef = ref
            box.lock.unlock()

            if DNSServiceSetDispatchQueue(ref, queue) != kDNSServiceErr_NoError {
                box.finish(nil)
                return
            }

            queue.asyncAfter(deadline: .now() + timeout) {
                box.finish(nil)
            }
        }
    }

    private static func resolveAddresses(hostname: String, timeout: TimeInterval) async -> [String] {
        final class AddrBox: @unchecked Sendable {
            let lock = NSLock()
            var finished = false
            var graceScheduled = false
            var addresses: [String] = []
            var continuation: CheckedContinuation<[String], Never>?
            var serviceRef: DNSServiceRef?

            func add(_ ip: String) {
                lock.lock()
                if !addresses.contains(ip) {
                    addresses.append(ip)
                }
                lock.unlock()
            }

            func hasIPv4() -> Bool {
                lock.lock()
                let found = addresses.contains { !$0.contains(":") }
                lock.unlock()
                return found
            }

            func hasAnyAddress() -> Bool {
                lock.lock()
                let found = !addresses.isEmpty
                lock.unlock()
                return found
            }

            func scheduleGraceIfNeeded(on queue: DispatchQueue, delay: TimeInterval) {
                lock.lock()
                if finished || graceScheduled {
                    lock.unlock()
                    return
                }
                graceScheduled = true
                lock.unlock()
                queue.asyncAfter(deadline: .now() + delay) {
                    self.finish()
                }
            }

            func finish() {
                lock.lock()
                if finished {
                    lock.unlock()
                    return
                }
                finished = true
                let cont = continuation
                continuation = nil
                let ref = serviceRef
                serviceRef = nil
                let result = addresses
                lock.unlock()
                if let ref {
                    DNSServiceRefDeallocate(ref)
                }
                cont?.resume(returning: result)
            }
        }

        final class AddrContext: @unchecked Sendable {
            let box: AddrBox
            let queue: DispatchQueue
            let graceDelay: TimeInterval

            init(box: AddrBox, queue: DispatchQueue, graceDelay: TimeInterval) {
                self.box = box
                self.queue = queue
                self.graceDelay = graceDelay
            }
        }

        let box = AddrBox()
        let queue = DispatchQueue(label: "com.acidscope.cli.bonjour-addr")
        let addrContext = AddrContext(box: box, queue: queue, graceDelay: min(timeout, 0.25))

        return await withCheckedContinuation { continuation in
            box.lock.lock()
            box.continuation = continuation
            box.lock.unlock()

            let context = Unmanaged.passUnretained(addrContext).toOpaque()
            var ref: DNSServiceRef?
            let err = DNSServiceGetAddrInfo(
                &ref,
                0,
                0,
                DNSServiceProtocol(kDNSServiceProtocol_IPv4 | kDNSServiceProtocol_IPv6),
                hostname,
                { _, flags, _, errorCode, _, address, _, context in
                    guard let context else { return }
                    let ctx = Unmanaged<AddrContext>.fromOpaque(context).takeUnretainedValue()
                    let addrBox = ctx.box

                    if errorCode == kDNSServiceErr_NoError,
                       (flags & kDNSServiceFlagsAdd) != 0,
                       let address {
                        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        let len = socklen_t(address.pointee.sa_len)
                        if getnameinfo(address, len, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                            let ip = String(decoding: buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
                            let lower = ip.lowercased()
                            if !lower.hasPrefix("169.254.") && !lower.hasPrefix("fe80:") {
                                addrBox.add(ip)
                            }
                        }
                    } else if errorCode != kDNSServiceErr_NoError && errorCode != kDNSServiceErr_NoSuchRecord {
                        addrBox.finish()
                        return
                    }

                    if (flags & kDNSServiceFlagsMoreComing) == 0 {
                        if addrBox.hasIPv4() {
                            addrBox.finish()
                        } else if addrBox.hasAnyAddress() {
                            addrBox.scheduleGraceIfNeeded(on: ctx.queue, delay: ctx.graceDelay)
                        }
                    }
                },
                context
            )

            guard err == kDNSServiceErr_NoError, let ref else {
                box.finish()
                return
            }
            box.lock.lock()
            if box.finished {
                box.lock.unlock()
                DNSServiceRefDeallocate(ref)
                return
            }
            box.serviceRef = ref
            box.lock.unlock()

            if DNSServiceSetDispatchQueue(ref, queue) != kDNSServiceErr_NoError {
                box.finish()
                return
            }

            queue.asyncAfter(deadline: .now() + timeout) {
                box.finish()
            }
        }
    }
}
#else
import NIOCore
import NIOPosix

/// Zero-daemon pure-Swift mDNS UDP multicast discoverer for Linux and Windows.
public final class MDNSAcidScopeDiscoverer: AcidScopeDiscovering, @unchecked Sendable {
    public init() {}

    public func discover(timeout: TimeInterval = 2.0) async throws -> [DiscoveredAcidScopeHost] {
        let clampedTimeout = max(0.25, min(timeout, 30.0))
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        var boundChannel: Channel?

        do {
            let collector = MDNSMessageCollector()
            let bootstrap = DatagramBootstrap(group: group)
                .channelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
                .channelInitializer { channel in
                    channel.pipeline.addHandler(MDNSInboundHandler(collector: collector))
                }

            let channel = try await bootstrap.bind(host: "0.0.0.0", port: 0).get()
            boundChannel = channel

            let multicastAddress = try SocketAddress.makeAddressResolvingHost(
                MDNSPacketCodec.multicastIPv4,
                port: Int(MDNSPacketCodec.multicastPort)
            )

            if let multicastChannel = channel as? MulticastChannel {
                try? await multicastChannel.joinGroup(multicastAddress).get()
            }

            let queryData = MDNSPacketCodec.encodeQuery(
                serviceName: MDNSPacketCodec.serviceFQDN,
                recordType: MDNSRecord.RecordType.ptr.rawValue,
                unicastResponse: true
            )
            var buffer = channel.allocator.buffer(capacity: queryData.count)
            buffer.writeBytes(queryData)
            try await channel.writeAndFlush(AddressedEnvelope(remoteAddress: multicastAddress, data: buffer)).get()

            let firstWait = min(clampedTimeout * 0.4, 0.5)
            try? await Task.sleep(nanoseconds: UInt64(firstWait * 1_000_000_000))

            var queriedSRV: Set<String> = []
            var queriedAddr: Set<String> = []

            func sendQueries(for messages: [MDNSMessage]) async {
                let unresolved = MDNSPacketCodec.unresolvedInstances(from: messages)
                for instance in unresolved where queriedSRV.insert(instance.lowercased()).inserted {
                    for rtype in [MDNSRecord.RecordType.srv, MDNSRecord.RecordType.txt] {
                        let data = MDNSPacketCodec.encodeQuery(
                            serviceName: instance + ".",
                            recordType: rtype.rawValue,
                            unicastResponse: true
                        )
                        var buf = channel.allocator.buffer(capacity: data.count)
                        buf.writeBytes(data)
                        try? await channel.writeAndFlush(AddressedEnvelope(remoteAddress: multicastAddress, data: buf)).get()
                    }
                }

                let missingHosts = MDNSPacketCodec.unresolvedHosts(from: messages)
                for targetHost in missingHosts where queriedAddr.insert(targetHost.lowercased()).inserted {
                    for rtype in [MDNSRecord.RecordType.a, MDNSRecord.RecordType.aaaa] {
                        let data = MDNSPacketCodec.encodeQuery(
                            serviceName: targetHost + ".",
                            recordType: rtype.rawValue,
                            unicastResponse: true
                        )
                        var buf = channel.allocator.buffer(capacity: data.count)
                        buf.writeBytes(data)
                        try? await channel.writeAndFlush(AddressedEnvelope(remoteAddress: multicastAddress, data: buf)).get()
                    }
                }
            }

            // Round 1: follow up missing SRV/TXT and A/AAAA records.
            await sendQueries(for: collector.snapshot())

            let remaining = max(0.05, clampedTimeout - firstWait)
            let secondWait = remaining * 0.5
            try? await Task.sleep(nanoseconds: UInt64(secondWait * 1_000_000_000))

            // Round 2: issue A/AAAA (or SRV/TXT) follow-ups for newly discovered SRV targets.
            await sendQueries(for: collector.snapshot())

            let finalWait = max(0.05, remaining - secondWait)
            try? await Task.sleep(nanoseconds: UInt64(finalWait * 1_000_000_000))

            let hosts = MDNSPacketCodec.extractHosts(from: collector.snapshot())
            try? await channel.close().get()
            try? await group.shutdownGracefully()
            return hosts
        } catch {
            if let channel = boundChannel {
                try? await channel.close().get()
            }
            try? await group.shutdownGracefully()
            throw error
        }
    }
}

private final class MDNSMessageCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [MDNSMessage] = []

    func append(_ message: MDNSMessage) {
        lock.lock()
        messages.append(message)
        lock.unlock()
    }

    func snapshot() -> [MDNSMessage] {
        lock.lock()
        let copy = messages
        lock.unlock()
        return copy
    }
}

private final class MDNSInboundHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = AddressedEnvelope<ByteBuffer>

    private let collector: MDNSMessageCollector

    init(collector: MDNSMessageCollector) {
        self.collector = collector
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var envelope = unwrapInboundIn(data)
        if let bytes = envelope.data.readBytes(length: envelope.data.readableBytes),
           let message = MDNSPacketCodec.decodeMessage(from: Data(bytes)),
           message.isResponse {
            collector.append(message)
        }
    }
}
#endif
