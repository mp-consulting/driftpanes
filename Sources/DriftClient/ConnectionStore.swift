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

    /// Adds the connection, or replaces the one with the same ID.
    func save(_ connection: SavedConnection) {
        if let index = connections.firstIndex(where: { $0.id == connection.id }) {
            connections[index] = connection
        } else {
            connections.append(connection)
        }
        store()
    }

    func delete(_ connection: SavedConnection) {
        connections.removeAll { $0.id == connection.id }
        store()
    }

    private func store() {
        do { try file.save(connections) } catch { errorMessage = "Couldn't save the connection list: \(error.localizedDescription)" }
        onChange?()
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
