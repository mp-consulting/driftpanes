import Foundation
import DriftCore
import Network
import Observation
import os

@Observable
final class AgentServer {
    private(set) var state = "Starting…"
    private(set) var isConnected = false
    private(set) var code: PairingCode
    private(set) var port: UInt16

    @ObservationIgnored private let log = Logger(subsystem: "com.mpconsulting.DriftpaneAgent", category: "server")
    @ObservationIgnored private let codeFile = SecretFile<String>(name: "agent-code")
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var session: Session?

    private static let portKey = "port"
    private static let name = Host.current().localizedName ?? "Mac"

    init() {
        port = UserDefaults.standard.string(forKey: Self.portKey).flatMap { Service.listeningPort(from: $0) } ?? Service.defaultPort
        code = codeFile.load().flatMap { PairingCode($0) } ?? .random()
        saveCode()
        listen()
    }

    /// Also disconnects whoever is connected with the old code.
    func resetCode() {
        code = .random()
        saveCode()
        session?.peer.close()
        listen()
    }

    /// Whoever is connected stays connected. New connections use the new port.
    func setPort(_ port: UInt16) {
        guard port != self.port else { return }
        self.port = port
        UserDefaults.standard.set(String(port), forKey: Self.portKey)
        listen()
    }

    private func saveCode() {
        do { try codeFile.save(code.value) } catch {
            log.error("Could not save the pairing code: \(error)")
        }
    }

    // MARK: Connections

    private func listen() {
        listener?.cancel()
        do {
            let parameters = code.networkParameters()
            parameters.allowLocalEndpointReuse = true
            let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port) ?? .any)
            listener.service = NWListener.Service(name: Self.name, type: Service.bonjourType)
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                Task { @MainActor in
                    guard let self, let listener, listener === self.listener else { return }
                    switch state {
                    case .ready: if !self.isConnected { self.state = "Waiting for a connection" }
                    case .waiting(let error), .failed(let error): self.state = "Can't listen on port \(self.port): \(error.localizedDescription)"
                    default: break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                let peer = PeerConnection(connection, answersDirectOffers: true)
                peer.start()
                Task { @MainActor in await self?.serve(peer) }
            }
            self.listener = listener
            listener.start(queue: .main)
        } catch {
            state = "Can't listen on port \(port): \(error.localizedDescription)"
        }
    }

    /// Events are handled strictly one after another, so input keeps its order.
    private func serve(_ peer: PeerConnection) async {
        for await event in peer.events {
            switch event {
            case .ready:
                // Only reached by a client that knows the code. The newest one wins,
                // so a client that lost its network can come straight back.
                endSession()
                beginSession(peer)
            case .packet(.message(let message)):
                guard let session, session.peer === peer else { return }
                await session.handle(message)
            case .packet(.file(let chunk)):
                if session?.peer === peer { session?.files.receive(chunk) }
            case .packet(.video), .packet(.sound):
                break
            case .closed(let reason):
                if let reason { log.notice("Connection closed: \(reason, privacy: .public)") }
                if session?.peer === peer { endSession() }
            }
        }
    }

    private func beginSession(_ peer: PeerConnection) {
        session = Session(peer: peer, name: Self.name)
        isConnected = true
        state = "Connected"
    }

    func endSession() {
        session?.end()
        session?.peer.close()
        session = nil
        isConnected = false
        state = "Waiting for a connection"
    }
}
