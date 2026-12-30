import AcidScopeProtocol
import Foundation
import Network
import Observation

@MainActor
@Observable
final class BonjourHostBrowser {
    private(set) var discoveredHosts: [DiscoveredHost] = []
    private(set) var isSearching: Bool = false
    private(set) var browserError: String?

    var onResolvedHost: (@MainActor (DiscoveredHost) -> Void)?

    private var browser: NWBrowser?
    private let queue = DispatchQueue(label: "com.acidscope.ios.bonjour")
    private var activeProbes: [String: NWConnection] = [:]
    private var hostsByServiceName: [String: DiscoveredHost] = [:]
    private var generation: Int = 0

    func start() {
        guard browser == nil else { return }
        browserError = nil
        isSearching = true
        generation += 1
        let currentGeneration = generation

        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(
            type: AcidScopeBonjourConstants.serviceType,
            domain: nil
        )
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true

        let nwBrowser = NWBrowser(for: descriptor, using: parameters)
        nwBrowser.stateUpdateHandler = { [weak self] state in
            let message: String?
            let searching: Bool
            switch state {
            case .ready:
                searching = true
                message = nil
            case .waiting(let error):
                searching = false
                message = Self.describe(error)
            case .failed(let error):
                searching = false
                message = Self.describe(error)
            case .cancelled:
                searching = false
                message = nil
            case .setup:
                searching = true
                message = nil
            @unknown default:
                searching = true
                message = nil
            }

            Task { @MainActor [weak self] in
                guard let self, self.generation == currentGeneration else { return }
                self.isSearching = searching
                self.browserError = message
            }
        }

        nwBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            let parsed = results.compactMap { Self.parseBrowseResult($0) }
            Task { @MainActor [weak self] in
                guard let self, self.generation == currentGeneration else { return }
                self.applyBrowseResults(parsed, generation: currentGeneration)
            }
        }

        browser = nwBrowser
        nwBrowser.start(queue: queue)
    }

    func stop() {
        generation += 1
        browser?.cancel()
        browser = nil
        for connection in activeProbes.values {
            connection.cancel()
        }
        activeProbes.removeAll()
        isSearching = false
    }

    func refresh() {
        stop()
        hostsByServiceName.removeAll()
        discoveredHosts = []
        start()
    }

    func isHostOnline(serverId: String, host: String? = nil) -> Bool {
        discoveredHosts.contains { discovered in
            if discovered.serverId == serverId {
                return true
            }
            if let host, let resolved = discovered.resolvedHost, resolved == host {
                return true
            }
            return false
        }
    }

    private func applyBrowseResults(_ entries: [ParsedBrowseEntry], generation: Int) {
        let activeNames = Set(entries.map(\.serviceName))

        // Remove stale entries and cancel their probes
        for name in Array(hostsByServiceName.keys) where !activeNames.contains(name) {
            hostsByServiceName.removeValue(forKey: name)
            activeProbes.removeValue(forKey: name)?.cancel()
        }

        for entry in entries {
            if var existing = hostsByServiceName[entry.serviceName] {
                existing.serverId = entry.serverId ?? existing.serverId
                existing.apiVersion = entry.apiVersion ?? existing.apiVersion
                existing.lastSeenAt = Date()
                hostsByServiceName[entry.serviceName] = existing
                if existing.resolvedHost == nil && activeProbes[entry.serviceName] == nil {
                    resolve(entry: entry, generation: generation)
                }
            } else {
                let host = DiscoveredHost(
                    id: entry.serverId ?? entry.serviceName,
                    serviceName: entry.serviceName,
                    serverId: entry.serverId,
                    apiVersion: entry.apiVersion,
                    isResolving: true,
                    lastSeenAt: Date()
                )
                hostsByServiceName[entry.serviceName] = host
                resolve(entry: entry, generation: generation)
            }
        }

        rebuildPublishedList()
    }

    private func resolve(entry: ParsedBrowseEntry, generation: Int) {
        activeProbes.removeValue(forKey: entry.serviceName)?.cancel()

        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let connection = NWConnection(to: entry.endpoint, using: params)
        activeProbes[entry.serviceName] = connection

        let completionGuard = OneShotGuard()
        let serviceName = entry.serviceName
        let probeQueue = queue

        connection.stateUpdateHandler = { [weak self, weak connection] state in
            switch state {
            case .ready:
                guard completionGuard.tryFire() else { return }
                let resolved = connection?.currentPath?.remoteEndpoint.flatMap { Self.extractHostPort(from: $0) }
                connection?.cancel()
                Task { @MainActor [weak self] in
                    guard let self, self.generation == generation else { return }
                    self.activeProbes.removeValue(forKey: serviceName)
                    self.finishResolution(
                        serviceName: serviceName,
                        host: resolved?.host,
                        port: resolved?.port
                    )
                }
            case .failed, .cancelled:
                guard completionGuard.tryFire() else { return }
                connection?.cancel()
                Task { @MainActor [weak self] in
                    guard let self, self.generation == generation else { return }
                    self.activeProbes.removeValue(forKey: serviceName)
                    self.finishResolution(serviceName: serviceName, host: nil, port: nil)
                }
            default:
                break
            }
        }

        connection.start(queue: probeQueue)

        probeQueue.asyncAfter(deadline: .now() + 4.0) { [weak self, weak connection] in
            guard completionGuard.tryFire() else { return }
            connection?.cancel()
            Task { @MainActor [weak self] in
                guard let self, self.generation == generation else { return }
                self.activeProbes.removeValue(forKey: serviceName)
                self.finishResolution(serviceName: serviceName, host: nil, port: nil)
            }
        }
    }

    private func finishResolution(serviceName: String, host: String?, port: UInt16?) {
        guard var existing = hostsByServiceName[serviceName] else { return }
        existing.isResolving = false
        if let host, let port {
            existing.resolvedHost = host
            existing.resolvedPort = port
            existing.lastSeenAt = Date()
        }
        hostsByServiceName[serviceName] = existing
        rebuildPublishedList()

        if existing.resolvedHost != nil, existing.resolvedPort != nil {
            onResolvedHost?(existing)
        }
    }

    private func rebuildPublishedList() {
        discoveredHosts = hostsByServiceName.values.sorted { lhs, rhs in
            if lhs.serviceName != rhs.serviceName {
                return lhs.serviceName.localizedCaseInsensitiveCompare(rhs.serviceName) == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }

    // MARK: - Helpers

    private struct ParsedBrowseEntry: @unchecked Sendable {
        let serviceName: String
        let endpoint: NWEndpoint
        let serverId: String?
        let apiVersion: Int?
    }

    private final class OneShotGuard: @unchecked Sendable {
        private let lock = NSLock()
        private var fired = false

        func tryFire() -> Bool {
            lock.withLock {
                if fired { return false }
                fired = true
                return true
            }
        }
    }

    private nonisolated static func parseBrowseResult(_ result: NWBrowser.Result) -> ParsedBrowseEntry? {
        guard case .service(let name, _, _, _) = result.endpoint else {
            return nil
        }

        var serverId: String?
        var apiVersion: Int?
        if case .bonjour(let txtRecord) = result.metadata {
            serverId = txtRecord[AcidScopeBonjourConstants.TXTRecordKey.serverId]
            if let rawVer = txtRecord[AcidScopeBonjourConstants.TXTRecordKey.version] {
                apiVersion = Int(rawVer)
            }
        }

        return ParsedBrowseEntry(
            serviceName: name,
            endpoint: result.endpoint,
            serverId: serverId,
            apiVersion: apiVersion
        )
    }

    private nonisolated static func extractHostPort(from endpoint: NWEndpoint) -> (host: String, port: UInt16)? {
        guard case .hostPort(let nwHost, let nwPort) = endpoint else {
            return nil
        }
        let port = nwPort.rawValue
        guard port > 0 else { return nil }

        switch nwHost {
        case .ipv4(let address):
            let bytes = [UInt8](address.rawValue)
            guard bytes.count == 4 else { return nil }
            let ip = bytes.map(String.init).joined(separator: ".")
            return (ip, port)
        case .ipv6(let address):
            let bytes = [UInt8](address.rawValue)
            // Unwrap IPv4-mapped IPv6 addresses (::ffff:a.b.c.d)
            if bytes.count == 16,
               bytes[0..<10].allSatisfy({ $0 == 0 }),
               bytes[10] == 0xFF, bytes[11] == 0xFF {
                let ip = bytes[12..<16].map(String.init).joined(separator: ".")
                return (ip, port)
            }
            let raw = address.debugDescription
            let stripped = raw.split(separator: "%", maxSplits: 1).first.map(String.init) ?? raw
            return (stripped, port)
        case .name(let hostname, _):
            return (hostname, port)
        @unknown default:
            return nil
        }
    }

    private nonisolated static func describe(_ error: NWError) -> String {
        switch error {
        case .dns(let code):
            if code == -65570 { // kDNSServiceErr_PolicyDenied
                return "Local Network permission denied. Enable it in Settings → Privacy & Security → Local Network."
            }
            return "Bonjour discovery error (\(code))."
        default:
            return error.localizedDescription
        }
    }
}
