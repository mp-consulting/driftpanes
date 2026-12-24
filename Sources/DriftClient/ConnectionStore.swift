import AppKit
import DriftCore
import Network
import Observation

/// The saved connections, and the agents found on this network.
@Observable
final class ConnectionStore {
    private(set) var connections: [SavedConnection]
    /// Names of the agents on this network. Settable for screenshots.
    var agents: [String] = []
    var errorMessage: String?
    /// What the open editor would do to the halo of a connection. Windows show it at once.
    @ObservationIgnored var haloPreview: (id: UUID, style: HaloStyle?)? { didSet { onHaloPreview?() } }
    @ObservationIgnored var onHaloPreview: (() -> Void)?
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private let file: SecretFile<[SavedConnection]>
    @ObservationIgnored private var browser: NWBrowser?

    init(file: SecretFile<[SavedConnection]> = SecretFile(name: "connections")) {
        self.file = file
        connections = []
        // Lists from before there were colors get different ones, too.
        for var connection in file.load() ?? [] {
            connection.color = connection.color ?? unusedColor
            connections.append(connection)
        }
        browse()
    }

    /// From the editor. It was opened a while ago, so whatever it doesn't show may be newer than what it knows. Another code means pairing again.
    func saveEdited(_ connection: SavedConnection) {
        var connection = connection
        let old = connections.first { $0.id == connection.id }
        connection.key = old?.code == connection.code ? old?.key : nil
        if let old {
            (connection.wakeAddresses, connection.places) = (old.wakeAddresses, old.places)
            (connection.userID, connection.mac) = (old.userID, old.mac)
            (connection.hearsApps, connection.fitsScreen, connection.isCollapsed) = (old.hearsApps, old.fitsScreen, old.isCollapsed)
        }
        save(connection)
    }

    /// The connection that paired gets the key, and so do the others to the same Mac, whose code has just been used up. A code is as good
    /// as a name: no two agents have the same. Changes nothing if it can't be saved, or the key would be used and then lost.
    func saveKey(_ key: SavedConnection.Key, code: String) -> Bool {
        let before = connections
        for index in connections.indices where connections[index].id == key.id || connections[index].key?.id == key.id
            || connections[index].key == nil && PairingCode(connections[index].code) == PairingCode(code) {
            connections[index].key = key
        }
        guard store() else {
            connections = before
            return false
        }
        return true
    }

    /// Adds the connection, or replaces the one with the same ID. Returns whether it's on the disk.
    @discardableResult
    func save(_ connection: SavedConnection) -> Bool {
        if let index = connections.firstIndex(where: { $0.id == connection.id }) {
            connections[index] = connection
        } else {
            connections.append(connection)
        }
        return store()
    }

    /// The Macs the user added, each followed by the others who use it.
    var listed: [SavedConnection] {
        let owners = connections.filter { connection in !connections.contains { $0.id == connection.mac } }
        return owners.flatMap { owner in [owner] + connections.filter { $0.mac == owner.id } }
    }

    /// Of someone on the Mac that `connection` leads to, whoever that one is for. Also one that the user added with the same `route`.
    func connection(for user: MacUser, besides connection: SavedConnection, route: SavedConnection.Route) -> SavedConnection? {
        connections.first { $0.macID == connection.macID && $0.userID == user.id } ?? connections.first { $0.route == route && $0.isFor(user.id) }
    }

    /// Under its Mac, the name of that Mac isn't needed again.
    func listedName(of connection: SavedConnection) -> String {
        guard let owner = connections.first(where: { $0.id == connection.mac }) else { return connection.name }
        let start = Self.name(of: "", on: owner.name)
        return connection.name.hasPrefix(start) && connection.name.count > start.count ? String(connection.name.dropFirst(start.count)) : connection.name
    }

    static func name(of user: String, on mac: String) -> String { "\(mac) – \(user)" }

    /// The others who use that Mac stay, and the first of them takes its place.
    func delete(_ connection: SavedConnection) {
        connections.removeAll { $0.id == connection.id }
        if let heir = connections.firstIndex(where: { $0.mac == connection.id }) {
            let id = connections[heir].id
            connections[heir].mac = nil
            for index in connections.indices where connections[index].mac == connection.id { connections[index].mac = id }
        }
        store()
    }

    @discardableResult
    private func store() -> Bool {
        defer { onChange?() }
        do { try file.save(connections) } catch {
            errorMessage = "Couldn't save the connection list: \(error.localizedDescription)"
            return false
        }
        return true
    }

    /// The first color no other connection has, or the one the fewest have.
    var unusedColor: ConnectionColor {
        let used = connections.compactMap(\.color)
        let fewest = ConnectionColor.allCases.map { color in used.count { $0 == color } }.min()
        return ConnectionColor.allCases.first { color in used.count { $0 == color } == fewest } ?? .blue
    }

    /// Agents on this network that aren't in the list yet.
    var newAgents: [String] {
        agents.filter { name in !connections.contains { $0.route == .network(serviceName: name) } }
    }

    private func browse() {
        let browser = NWBrowser(for: .bonjour(type: Service.bonjourType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let agents = results.compactMap { result -> String? in
                guard case .service(let name, _, _, _) = result.endpoint else { return nil }
                return name
            }
            Task { @MainActor in self?.agents = agents.sorted() }
        }
        browser.start(queue: .main)
        self.browser = browser
    }
}
