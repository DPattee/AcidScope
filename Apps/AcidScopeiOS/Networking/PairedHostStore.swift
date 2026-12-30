import AcidScopeProtocol
import Foundation
import Observation

@MainActor
@Observable
final class PairedHostStore {
    private enum Keys {
        static let hosts = "acidscope.ios.pairedHosts"
        static let activeHostId = "acidscope.ios.activeHostId"
    }

    private let defaults: UserDefaults
    private let tokenStore: any KeychainTokenStoring
    private let encoder = AcidScopeJSONCodec.makeEncoder()
    private let decoder = AcidScopeJSONCodec.makeDecoder()

    private(set) var hosts: [PairedHost] = []
    private(set) var activeHostId: String?

    var activeHost: PairedHost? {
        guard let activeHostId else { return nil }
        return hosts.first { $0.id == activeHostId }
    }

    init(
        userDefaults: UserDefaults = .standard,
        tokenStore: any KeychainTokenStoring = KeychainStore()
    ) {
        self.defaults = userDefaults
        self.tokenStore = tokenStore
        load()
    }

    func upsertHost(_ host: PairedHost, token: String) throws {
        try tokenStore.saveToken(token, forServerId: host.id)
        if let index = hosts.firstIndex(where: { $0.id == host.id }) {
            hosts[index] = host
        } else {
            hosts.append(host)
        }
        activeHostId = host.id
        persist()
    }

    func token(forServerId serverId: String) -> String? {
        try? tokenStore.loadToken(forServerId: serverId)
    }

    func selectHost(id: String) {
        guard hosts.contains(where: { $0.id == id }) else { return }
        activeHostId = id
        persist()
    }

    func removeHost(id: String) {
        try? tokenStore.deleteToken(forServerId: id)
        hosts.removeAll { $0.id == id }
        if activeHostId == id {
            activeHostId = hosts.first?.id
        }
        persist()
    }

    @discardableResult
    func updateEndpointIfKnown(
        serverId: String,
        host: String,
        port: UInt16,
        serverName: String? = nil
    ) -> Bool {
        guard let index = hosts.firstIndex(where: { $0.id == serverId }) else {
            return false
        }
        var changed = false
        if hosts[index].host != host {
            hosts[index].host = host
            changed = true
        }
        if hosts[index].port != port {
            hosts[index].port = port
            changed = true
        }
        if let serverName, !serverName.isEmpty, hosts[index].serverName != serverName {
            hosts[index].serverName = serverName
            changed = true
        }
        if changed {
            persist()
        }
        return changed
    }

    func markConnected(serverId: String, at date: Date = Date()) {
        guard let index = hosts.firstIndex(where: { $0.id == serverId }) else {
            return
        }
        hosts[index].lastConnectedAt = date
        persist()
    }

    func updateServerName(serverId: String, name: String) {
        guard !name.isEmpty,
              let index = hosts.firstIndex(where: { $0.id == serverId }),
              hosts[index].serverName != name else {
            return
        }
        hosts[index].serverName = name
        persist()
    }

    private func load() {
        if let data = defaults.data(forKey: Keys.hosts),
           let decoded = try? decoder.decode([PairedHost].self, from: data) {
            hosts = decoded
        } else {
            hosts = []
        }

        let storedActive = defaults.string(forKey: Keys.activeHostId)
        if let storedActive, hosts.contains(where: { $0.id == storedActive }) {
            activeHostId = storedActive
        } else {
            activeHostId = hosts.first?.id
        }
    }

    private func persist() {
        if let data = try? encoder.encode(hosts) {
            defaults.set(data, forKey: Keys.hosts)
        }
        defaults.set(activeHostId, forKey: Keys.activeHostId)
    }
}
