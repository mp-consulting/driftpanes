import DriftCore
import Foundation
import Network
import Observation
import os

/// The way to one Mac's agent, straight or through SSH, and whether anything still gets through.
@Observable
final class AgentLink {
    /// Nothing has arrived from the other Mac for a while, so what the windows show may be old.
    private(set) var isStalled = false
    /// Video and sound come straight from the other Mac, not through a tunnel.
    private(set) var isDirect = false
    private(set) var directSummary = ""
    /// Tests shorten it.
    @ObservationIgnored var stallTime = Duration.seconds(3)
    /// How many pulses in a row may go unanswered before the connection counts as lost. Not a time: after sleep the other Mac gets a chance to answer.
    @ObservationIgnored var stallLimit = 20
    /// It ended because of that, and not from the other side.
    @ObservationIgnored private(set) var hasGivenUp = false
    /// Only from the connection that is open now. After `closed` it's up to the receiver to call `close`.
    @ObservationIgnored var onEvent: (PeerConnection.Event) -> Void = { _ in }
    @ObservationIgnored var onStall: (Bool) -> Void = { _ in }

    @ObservationIgnored private(set) var peer: PeerConnection?
    @ObservationIgnored private var tunnel: SSHTunnel?
    @ObservationIgnored private var isTunnelRefused = false
    /// The last attempt failed although the other Mac is awake: it didn't let this one in.
    var wasRefused: Bool { peer?.wasRefused ?? isTunnelRefused }
    /// The last attempt failed because macOS keeps this app from the local network. Tests say so themselves.
    var wasKeptFromLocalNetwork: Bool { peer.map(isKept) ?? false }
    @ObservationIgnored var isKept: (PeerConnection) -> Bool = { $0.wasKeptFromLocalNetwork }
    @ObservationIgnored private var pulse: Task<Void, Never>?
    @ObservationIgnored private let sshExecutable: URL
    @ObservationIgnored private let log = Logger(subsystem: "com.mpconsulting.Driftpane", category: "connection")

    init(sshExecutable: URL) { self.sshExecutable = sshExecutable }

    func open(_ route: SavedConnection.Route, key: PeerKey) throws {
        close()
        hasGivenUp = false
        switch route {
        case .network(let service):
            start(.service(name: service, type: Service.bonjourType, domain: "local.", interface: nil), key: key, isElsewhere: { _ in false })
        case .address(let host, let port):
            start(.hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? .any), key: key, isElsewhere: Self.isElsewhere)
        case .ssh(let destination, let port, let agentPort):
            let tunnel = try SSHTunnel(destination: destination, port: port, agentPort: agentPort ?? Service.defaultPort, executable: sshExecutable)
            self.tunnel = tunnel
            Task {
                do {
                    let localPort = try await tunnel.open()
                    // The user may have cancelled meanwhile.
                    guard self.tunnel === tunnel else { return tunnel.close() }
                    // Through SSH it could be anywhere.
                    start(.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: localPort)!), key: key, isElsewhere: { _ in true })
                } catch {
                    guard self.tunnel === tunnel else { return }
                    isTunnelRefused = (error as? SSHTunnel.Failure)?.isRefusal == true
                    onEvent(.closed(error.localizedDescription))
                }
            }
        }
    }

    private func start(_ endpoint: NWEndpoint, key: PeerKey, isElsewhere: @escaping (PeerConnection) -> Bool) {
        let peer = PeerConnection(NWConnection(to: endpoint, using: key.connecting()))
        self.peer = peer
        peer.start()
        let patience = Task {
            try? await Task.sleep(for: .seconds(30))
            if !Task.isCancelled { peer.close(reason: "No answer.") }
        }
        Task {
            defer { patience.cancel() }
            for await event in peer.events {
                guard peer === self.peer else { return }
                if case .ready = event {
                    patience.cancel()
                    watchForStalls(peer)
                    peer.lookForDirectWay(usesInternet: isElsewhere(peer))
                }
                onEvent(event)
            }
        }
    }

    func close() {
        let old = peer
        // Cleared first, so that nothing more is sent or received.
        peer = nil
        old?.close()
        tunnel?.close()
        tunnel = nil
        isTunnelRefused = false
        pulse?.cancel()
        isStalled = false
        isDirect = false
    }

    func send(_ message: ClientMessage) { peer?.send(message) }

    /// Whether the other Mac is on another network, as far as can be told.
    private static func isElsewhere(_ peer: PeerConnection) -> Bool {
        guard case .hostPort(.ipv4(let address), _) = peer.remoteEndpoint else { return false }
        let bytes = [UInt8](address.rawValue)
        return !(bytes[0] == 10 || bytes[0] == 127 || (bytes[0], bytes[1]) == (192, 168) || (bytes[0], bytes[1]) == (169, 254)
            || bytes[0] == 172 && (16...31).contains(bytes[1]))
    }

    /// A window that doesn't change sends nothing, so its silence says nothing about the network.
    private func watchForStalls(_ peer: PeerConnection) {
        pulse?.cancel()
        pulse = Task { [weak self] in
            var stalls = 0
            while !Task.isCancelled {
                peer.ping()
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                let isStalled = peer.silence.map { $0 > stallTime } ?? false
                if isStalled != self.isStalled { self.isStalled = isStalled }
                if peer.isDirect != isDirect {
                    isDirect.toggle()
                    log.notice("Video and sound go \(self.isDirect ? "directly" : "through the main connection", privacy: .public)")
                }
                if let summary = peer.directSummary, summary != directSummary { directSummary = summary }
                onStall(isStalled)
                stalls = isStalled ? stalls + 1 : 0
                if stalls >= stallLimit {
                    hasGivenUp = true
                    return peer.close(reason: "It stopped answering.")
                }
            }
        }
    }
}
