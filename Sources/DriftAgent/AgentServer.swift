import AppKit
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
    /// The Macs that have a key of their own.
    private(set) var clients: [PairedClient]

    @ObservationIgnored private let log = Logger(subsystem: "com.mpconsulting.DriftpaneAgent", category: "server")
    @ObservationIgnored private let codeFile: SecretFile<String>
    @ObservationIgnored private let clientsFile: SecretFile<[PairedClient]>
    @ObservationIgnored private let system: AgentSystem
    @ObservationIgnored let activity: ActivityLog
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var isRestarting = false
    @ObservationIgnored private var session: Session?
    @ObservationIgnored private var visitor = Visitor()

    /// Who is connected, for the log. One per session, since some of its work ends after the next one has begun.
    private final class Visitor {
        /// Of its key.
        var id: UUID?
        var name: String?
        var event: UUID?
    }
    /// Goes up when a code or key stops being valid.
    @ObservationIgnored private var lockChanges = 0
    /// Off in tests.
    @ObservationIgnored private let isAnnounced: Bool

    private static let unconfirmedLimit = 5
    private static let portKey = "port"
    private static let numberKey = "number"
    private static let name = Host.current().localizedName ?? "Mac"
    static let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String

    /// The agents of the others on this Mac. `nil` in most tests.
    private var registry: AgentRegistry? { system.registry }
    /// It has never run before for this user.
    @ObservationIgnored let isNew: Bool
    /// Its clients know the port. Until then any free one will do.
    @ObservationIgnored private var isSettled: Bool
    /// In use by others, the last one just now.
    @ObservationIgnored private var triedPorts: [UInt16] = []

    /// Tests give a folder and a port of their own.
    init(directory: URL = .applicationSupportDirectory, port: UInt16? = nil, isAnnounced: Bool = true, activity: ActivityLog = ActivityLog(), system: AgentSystem = AgentSystem()) {
        self.activity = activity
        self.system = system
        self.isAnnounced = isAnnounced
        codeFile = SecretFile(name: "agent-code", directory: directory)
        clientsFile = SecretFile(name: "agent-clients", directory: directory)
        clients = clientsFile.load() ?? []
        let savedCode = codeFile.load(), chosenPort = port ?? UserDefaults.standard.string(forKey: Self.portKey).flatMap { Service.listeningPort(from: $0) }
        isNew = savedCode == nil
        isSettled = savedCode != nil || chosenPort != nil
        // One from before there were several has the default port, and never said so.
        self.port = chosenPort ?? (savedCode == nil ? system.registry.map { AgentPorts.free(besides: $0.takenPorts) } : nil) ?? Service.defaultPort
        code = savedCode.flatMap { PairingCode($0) } ?? .random()
        saveCode()
        listen()
    }

    /// Each agent has a name of its own on the local network, also while the others aren't there: a connection is saved by that name, and has a key
    /// that only this agent knows. The first one is called like the Mac.
    private var number: Int {
        if let saved = UserDefaults.standard.object(forKey: Self.numberKey) as? Int { return saved }
        return registry?.freeNumber(from: isNew ? AgentPorts.number(for: port) : 1) ?? 1
    }

    private var service: NWListener.Service? {
        isAnnounced ? NWListener.Service(name: registry?.service(number) ?? Self.name, type: Service.bonjourType) : nil
    }

    /// The port and the number are this user's own from now on, whoever logs in first the next time.
    private func isListening() {
        if !isConnected { state = "Waiting for a connection" }
        (isSettled, triedPorts) = (true, [])
        guard let registry, let port = listeningPort else { return }
        let number = number
        // Any port, in tests.
        if self.port != 0 {
            UserDefaults.standard.set(String(port), forKey: Self.portKey)
            UserDefaults.standard.set(number, forKey: Self.numberKey)
        }
        do { try registry.announce(port, number: number) } catch { log.error("The agents of other users can't find this one: \(error)") }
    }

    /// Returns whether it goes to another port. That one is saved only once it's listening there.
    private func leavePort() -> Bool {
        guard let registry else { return false }
        triedPorts.append(port)
        guard let next = AgentPorts.next(after: triedPorts, isSettled: isSettled, taken: registry.takenPorts) else {
            triedPorts = []
            return false
        }
        // There, too, nobody looks for it yet.
        (port, isSettled) = (next, false)
        listen()
        return true
    }

    func copyCode() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code.formatted, forType: .string)
    }

    /// For the user. Also disconnects whoever is connected, maybe with the old code. Paired Macs can come back.
    /// Returns whether it lasts: if it couldn't be saved, the old code is back after a restart.
    @discardableResult
    func resetCode() -> Bool {
        activity.add(.pairing, "New pairing code")
        defer { endSession() }
        return changeCode()
    }

    @discardableResult
    private func changeCode() -> Bool {
        code = .random()
        lockChanges += 1
        defer { listen() }
        return saveCode()
    }

    /// Its key opens nothing any more. macOS doesn't say which key a connection came with, so the current one ends in any case.
    /// Returns whether it lasts: if it couldn't be saved, the Mac may be back after a restart.
    func remove(_ client: PairedClient) -> Bool {
        let left = clients.filter { $0.id != client.id }
        let isSaved = saveClients(left)
        clients = left
        activity.add(.pairing, "Removed, its key no longer works", mac: client.name)
        defer { endSession() }
        // It may know the code, too.
        return changeCode() && isSaved
    }

    // MARK: Pairing

    /// The code proves that the user gave it to this client: one that was let in with its own key doesn't know it.
    private func pair(_ id: UUID, name: String, code entered: String, on peer: PeerConnection) {
        guard PairingCode(entered) == code else { return }
        let client = PairedClient(id: id, name: name)
        // The others may have saved a key without having come back to say so. Only a few, or they would pile up.
        let others = clients.filter { $0.id != id }, unconfirmed = others.filter { !$0.isConfirmed }.dropLast(Self.unconfirmedLimit - 1).map(\.id)
        guard saveClients(others.filter { !unconfirmed.contains($0.id) } + [client]) else { return }
        listen()
        peer.send(.paired(key: client.secret))
    }

    /// Only now is it safe to give up the code: the client can come back without it.
    private func confirm(_ id: UUID) {
        guard let index = clients.firstIndex(where: { $0.id == id && !$0.isConfirmed }) else { return }
        var confirmed = clients
        confirmed[index].isConfirmed = true
        guard saveClients(confirmed) else { return }
        activity.add(.pairing, "Paired, and the pairing code changed", mac: confirmed[index].name)
        changeCode()
    }

    private func saveClients(_ new: [PairedClient]) -> Bool {
        do { try clientsFile.save(new) } catch {
            log.error("Could not save the paired Macs: \(error)")
            return false
        }
        clients = new
        return true
    }

    /// Whoever is connected stays connected. New connections use the new port.
    func setPort(_ port: UInt16) {
        guard port != self.port else { return }
        (self.port, isSettled) = (port, true)
        UserDefaults.standard.set(String(port), forKey: Self.portKey)
        listen()
    }

    @discardableResult
    private func saveCode() -> Bool {
        do { try codeFile.save(code.value) } catch {
            log.error("Could not save the pairing code: \(error)")
            return false
        }
        return true
    }

    // MARK: Connections

    /// Differs from `port` only if that is 0, for any.
    var listeningPort: UInt16? { listener?.port?.rawValue }

    /// Starts anew with the current port and keys. The old one has to be gone first: until then macOS says the port is in use.
    private func listen() {
        guard !isRestarting else { return }
        guard let old = listener else { return startListener() }
        isRestarting = true
        listener = nil
        old.stateUpdateHandler = { [weak self] state in
            guard case .cancelled = state else { return }
            Task { @MainActor in
                guard let self, self.isRestarting else { return }
                self.isRestarting = false
                self.startListener()
            }
        }
        old.cancel()
    }

    private func startListener() {
        do {
            let parameters = PeerKey.accepting([code.key] + clients.map(\.key))
            parameters.allowLocalEndpointReuse = true
            let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port) ?? .any)
            listener.service = service
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                Task { @MainActor in
                    guard let self, let listener, listener === self.listener else { return }
                    switch state {
                    case .ready: self.isListening()
                    case .waiting(let error): self.state = "Can't listen on port \(self.port): \(error.localizedDescription)"
                    case .failed(let error):
                        if error == .posix(.EADDRINUSE), self.leavePort() { return }
                        self.state = "Can't listen on port \(self.port): \(error.localizedDescription)"
                        // Nobody may be near to do it by hand.
                        try? await Task.sleep(for: .seconds(5))
                        if listener === self.listener { self.listen() }
                    default: break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self, lockChanges] connection in
                let peer = PeerConnection(connection, answersDirectOffers: true)
                peer.start()
                Task { @MainActor in await self?.serve(peer, lockChanges: lockChanges) }
            }
            self.listener = listener
            listener.start(queue: .main)
        } catch {
            state = "Can't listen on port \(port): \(error.localizedDescription)"
        }
    }

    /// Was let in while another client is connected. What it says first tells whether it takes over.
    private final class Arrival { var isPending = false }

    /// Events are handled in order. `Session` lets input wait for input, and nothing else.
    /// `lockChanges` is as of when the listener that let it in was started.
    private func serve(_ peer: PeerConnection, lockChanges: Int) async {
        var wasLetIn = false
        let arrival = Arrival()
        for await event in peer.events {
            switch event {
            case .ready:
                // It was let in with a key that has been taken away since.
                guard lockChanges == self.lockChanges else { return peer.close() }
                // Only reached by a client that knows the code or has a key.
                wasLetIn = true
                guard session != nil else {
                    beginSession(peer)
                    continue
                }
                arrival.isPending = true
                // Older clients may have nothing to say.
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    if arrival.isPending { takeOver(arrival, with: peer, lockChanges: lockChanges) }
                }
            case .packet(let packet):
                if arrival.isPending {
                    // One that comes back by itself may only follow its own old session. The user is at the other Mac now.
                    if case .message(.client(.usesKey(let id, true))) = packet, session != nil, visitor.id != id {
                        arrival.isPending = false
                        log.notice("A client came back, but another one is connected")
                        return Self.replace(peer)
                    }
                    takeOver(arrival, with: peer, lockChanges: lockChanges)
                }
                guard let session, session.peer === peer else { return }
                switch packet {
                case .message(.client(.pair(let id, let name, let code))): pair(id, name: name, code: code, on: peer)
                case .message(.client(.usesKey(let id, _))):
                    visitor.id = id
                    // Only what it says: macOS doesn't tell which key was used. All that have one are trusted alike.
                    if let name = clients.first(where: { $0.id == id })?.name { identify(name) }
                    confirm(id)
                case .message(.client(let message)): session.handle(message)
                case .message(.shared(let message)): session.handle(message)
                case .file(let chunk): session.handle(chunk)
                case .sound(let sound): session.handle(sound)
                case .message(.agent), .message(.link), .video: break
                }
            case .closed(let reason):
                arrival.isPending = false
                if let reason { log.notice("Connection closed: \(reason, privacy: .public)") }
                if !wasLetIn, !peer.leftWithoutTrying { activity.add(.problem, "Refused a connection \(Self.origin(of: peer))") }
                if session?.peer === peer { endSession() }
            }
        }
    }

    /// The newest one wins, so a client that lost its network can come straight back.
    private func takeOver(_ arrival: Arrival, with peer: PeerConnection, lockChanges: Int) {
        arrival.isPending = false
        // The code or key may have been taken away while it waited.
        guard lockChanges == self.lockChanges else { return peer.close() }
        endSession(isReplaced: true)
        beginSession(peer)
    }

    /// The client hears of it and closes by itself. Closing right behind the message can lose it on the way, and that client would come back.
    private static func replace(_ peer: PeerConnection) {
        peer.send(.replaced)
        Task {
            try? await Task.sleep(for: .seconds(5))
            peer.close()
        }
    }

    private func beginSession(_ peer: PeerConnection) {
        let visitor = Visitor()
        self.visitor = visitor
        session = Session(peer: peer, name: Self.name, system: system) { [activity] kind, text in activity.add(kind, text, mac: visitor.name) }
        visitor.event = activity.add(.connection, "Connected \(Self.origin(of: peer))")
        isConnected = true
        state = "Connected"
    }

    private func identify(_ name: String) {
        guard visitor.name == nil else { return }
        visitor.name = name
        if let event = visitor.event { activity.rename(event, mac: name) }
    }

    /// The address only: the port is a different one each time.
    private static func origin(of peer: PeerConnection) -> String {
        guard case .hostPort(let host, _) = peer.remoteEndpoint else { return "from an unknown address" }
        let address = "\(host)".split(separator: "%").first.map(String.init) ?? "\(host)"
        return ["127.0.0.1", "::1"].contains(address) ? "through SSH" : "from \(address)"
    }

    func stop() {
        if let port = listeningPort { try? registry?.announce(port, number: number, isRunning: false) }
        isRestarting = false
        listener?.cancel()
        listener = nil
        endSession()
    }

    func endSession(isReplaced: Bool = false) {
        guard let session else { return }
        activity.add(.connection, "Disconnected", mac: visitor.name)
        session.end()
        if isReplaced { Self.replace(session.peer) } else { session.peer.close() }
        self.session = nil
        isConnected = false
        state = "Waiting for a connection"
    }
}
