import AppKit
import DriftCore
import Network
import Observation

@Observable
final class ClientModel {
    enum Phase: Equatable { case disconnected, connecting(String), connected(String) }

    private(set) var phase = Phase.disconnected
    private(set) var connections: [SavedConnection]
    /// Names of the agents on this network. Settable for screenshots.
    var agents: [String] = []
    private(set) var status: AgentStatus?
    private(set) var windows: [RemoteWindow] = []
    private(set) var floating: Set<UInt32> = []
    /// By app name.
    private(set) var icons: [String: NSImage] = [:]
    private(set) var thumbnails: [UInt32: NSImage] = [:]
    /// Thumbnails are only sent while the window list can be seen.
    @ObservationIgnored var isListVisible = false {
        didSet { if isListVisible != oldValue { peer?.send(.watchThumbnails(isListVisible)) } }
    }
    var errorMessage: String?

    @ObservationIgnored var menus: MenuMirror? { didSet { connectMenus() } }
    @ObservationIgnored private let file: SecretFile<[SavedConnection]>
    @ObservationIgnored private let sshExecutable: URL
    @ObservationIgnored private var tunnel: SSHTunnel?
    @ObservationIgnored private let clipboard: Clipboard
    @ObservationIgnored private var focusedID: UInt32?
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var peer: PeerConnection?
    @ObservationIgnored private(set) var controllers: [UInt32: RemoteWindowController] = [:]

    init(file: SecretFile<[SavedConnection]> = SecretFile(name: "connections"), clipboard: Clipboard = Clipboard(),
         sshExecutable: URL = URL(filePath: "/usr/bin/ssh")) {
        self.file = file
        self.sshExecutable = sshExecutable
        connections = file.load() ?? []
        self.clipboard = clipboard
        browse()
    }

    // MARK: Connection list

    /// Adds the connection, or replaces the one with the same ID.
    func save(_ connection: SavedConnection) {
        if let index = connections.firstIndex(where: { $0.id == connection.id }) {
            connections[index] = connection
        } else {
            connections.append(connection)
        }
        storeConnections()
    }

    func delete(_ connection: SavedConnection) {
        connections.removeAll { $0.id == connection.id }
        storeConnections()
    }

    private func storeConnections() {
        do { try file.save(connections) } catch { errorMessage = "Couldn't save the connection list: \(error.localizedDescription)" }
    }

    /// Agents on this network that aren't in the list yet.
    var newAgents: [String] {
        agents.filter { name in !connections.contains { $0.route == .network(serviceName: name) } }
    }

    // MARK: Connecting

    func connect(to connection: SavedConnection) {
        switch connection.route {
        case .network(let service):
            connect(name: connection.name, code: connection.code,
                    endpoint: .service(name: service, type: Service.bonjourType, domain: "local.", interface: nil))
        case .address(let host, let port):
            connect(name: connection.name, code: connection.code,
                    endpoint: .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? .any))
        case .ssh(let destination, let port, let agentPort):
            connectThroughSSH(connection, destination: destination, port: port, agentPort: agentPort ?? Service.defaultPort)
        }
    }

    private func connectThroughSSH(_ connection: SavedConnection, destination: String, port: UInt16?, agentPort: UInt16) {
        disconnect()
        errorMessage = nil
        do {
            let tunnel = try SSHTunnel(destination: destination, port: port, agentPort: agentPort, executable: sshExecutable)
            self.tunnel = tunnel
            phase = .connecting(connection.name)
            Task {
                do {
                    let localPort = try await tunnel.open()
                    // The user may have cancelled meanwhile.
                    guard self.tunnel === tunnel else { return tunnel.close() }
                    openPeer(name: connection.name, code: connection.code,
                             endpoint: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: localPort)!))
                } catch {
                    guard self.tunnel === tunnel else { return }
                    disconnect()
                    errorMessage = "Couldn't connect to \(connection.name). \(error.localizedDescription)"
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func connect(name: String, code: String, endpoint: NWEndpoint) {
        disconnect()
        errorMessage = nil
        openPeer(name: name, code: code, endpoint: endpoint)
    }

    private func openPeer(name: String, code: String, endpoint: NWEndpoint) {
        guard let code = PairingCode(code) else {
            disconnect()
            errorMessage = "The pairing code for \(name) isn't valid. Edit the connection and enter it again."
            return
        }
        phase = .connecting(name)
        let peer = PeerConnection(NWConnection(to: endpoint, using: code.networkParameters()))
        self.peer = peer
        peer.start()
        Task { await receive(from: peer, name: name) }
        Task {
            try? await Task.sleep(for: .seconds(10))
            if peer === self.peer, phase == .connecting(name) { peer.close(reason: "No answer.") }
        }
    }

    func disconnect() {
        let old = peer
        // Cleared first, so closing the floating windows below sends nothing.
        peer = nil
        old?.close()
        tunnel?.close()
        tunnel = nil
        controllers.values.forEach { $0.close() }
        controllers = [:]
        focusedID = nil
        menus?.restoreLocalMenus()
        floating = []
        windows = []
        icons = [:]
        thumbnails = [:]
        status = nil
        phase = .disconnected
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

    // MARK: Receiving

    private func receive(from peer: PeerConnection, name: String) async {
        for await event in peer.events {
            guard peer === self.peer else { return }
            switch event {
            case .ready:
                phase = .connected(name)
                if isListVisible { peer.send(.watchThumbnails(true)) }
            case .packet(.video(let frame)):
                view(for: frame.windowID)?.show(frame)
            case .packet(.message(let message)):
                handle(message)
            case .closed(let reason):
                let wasConnecting = phase == .connecting(name)
                disconnect()
                errorMessage = wasConnecting
                    ? "Couldn't connect to \(name). Check the pairing code and that the agent is running. (\(reason ?? "connection refused"))"
                    : "Disconnected from \(name). \(reason ?? "")"
            }
        }
    }

    private func handle(_ message: Message) {
        switch message {
        case .status(let status):
            self.status = status
        case .windows(let windows):
            self.windows = windows
            thumbnails = thumbnails.filter { id, _ in windows.contains { $0.id == id } }
            let byID = Dictionary(windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for (id, controller) in controllers {
                if let window = byID[id] { controller.update(window) } else { controller.close() }
            }
        case .appIcon(let app, let png):
            icons[app] = NSImage(data: png)
        case .thumbnail(let id, let jpeg):
            if windows.contains(where: { $0.id == id }) { thumbnails[id] = NSImage(data: jpeg) }
        case .videoFormat(let id, let sets):
            view(for: id)?.setParameterSets(sets)
        case .cornerRadius(let id, let radius):
            controllers.values.first { $0.view(for: id) != nil }?.setCornerRadius(radius, for: id)
        case .popups(let popups):
            for (id, controller) in controllers { controller.updatePopups(popups.filter { $0.parentID == id }) }
        case .windowOpened(let id):
            if controllers[id] == nil, let window = windows.first(where: { $0.id == id }) { toggle(window) }
        case .windowDragStarted(let id):
            controllers[id]?.startWindowDrag()
        case .menu(let id, let entries):
            if id == focusedID { menus?.show(entries) }
        case .streamFailed(let id, let reason):
            controllers[id]?.close()
            errorMessage = "The remote window stopped: \(reason)"
        case .clipboard(let content):
            clipboard.write(content)
        case .watchThumbnails, .startStream, .stopStream, .requestKeyframe, .focus, .resize, .mouse, .scroll, .key, .releaseAllInput,
             .requestMenu, .performMenuItem:
            break
        }
    }

    // MARK: Floating windows

    func toggle(_ window: RemoteWindow) {
        if let controller = controllers[window.id] { return controller.close() }
        let id = window.id
        let controller = RemoteWindowController(
            window,
            send: { [weak self] in self?.peer?.send($0) },
            onFocus: { [weak self] in self?.focused(id) },
            onClose: { [weak self] in
                self?.controllers[id] = nil
                if self?.focusedID == id { self?.unfocus() }
                self?.floating.remove(id)
                self?.peer?.send(.stopStream(windowID: id))
            })
        controllers[id] = controller
        floating.insert(id)
        peer?.send(.startStream(windowID: id))
        controller.show()
    }

    private func view(for id: UInt32) -> RemoteView? {
        controllers[id]?.view(for: id) ?? controllers.values.lazy.compactMap { $0.view(for: id) }.first
    }

    var hasFocusedWindow: Bool { focusedID != nil }

    /// Stops mirroring the focused window. The remote window stays open.
    func stopMirroringFocused() { focusedID.flatMap { controllers[$0] }?.close() }

    /// Back to this app's own menus, for when its window list is in front.
    func unfocus() {
        focusedID = nil
        menus?.restoreLocalMenus()
    }

    private func focused(_ id: UInt32) {
        focusedID = id
        // The local clipboard is only sent when the user moves into a remote window.
        if let content = clipboard.newContent() { peer?.send(.clipboard(content)) }
        peer?.send(.requestMenu(windowID: id))
    }

    private func connectMenus() {
        menus?.onOpen = { [weak self] in
            if let self, let focusedID { peer?.send(.requestMenu(windowID: focusedID)) }
        }
        menus?.onPick = { [weak self] path, title in
            if let self, let focusedID { peer?.send(.performMenuItem(windowID: focusedID, path: path, title: title)) }
        }
    }
}
