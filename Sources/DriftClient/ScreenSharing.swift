import AppKit
import Network

/// Opens macOS's own Screen Sharing on the Mac behind a connection, for the whole screen.
final class ScreenSharing {
    private static let port: UInt16 = 5900
    /// Kept when Driftpanes disconnects, because Screen Sharing may still be using it.
    private var tunnel: (destination: String, port: UInt16?, ssh: SSHTunnel, localPort: UInt16)?
    private let sshExecutable: URL
    private let open: (URL) async throws -> Void

    init(sshExecutable: URL, open: @escaping (URL) async throws -> Void = { _ = try await NSWorkspace.shared.open($0, configuration: .init()) }) {
        self.sshExecutable = sshExecutable
        self.open = open
    }

    /// `found` is where a Mac on the local network turned out to be: only ever where its agent answered with the right key, since a name on the
    /// network can be anyone's, and the user types that Mac's password there.
    func show(_ connection: SavedConnection, found: NWEndpoint?) async throws {
        switch connection.route {
        case .address(let host, _):
            try await open(Self.url(host: host))
        case .network:
            guard case .hostPort(let host, _) = found else {
                throw SSHTunnel.Failure(errorDescription: "Its address isn't known yet. Open Screen Sharing from the Finder: Go → Network.")
            }
            try await open(Self.url(host: "\(host)"))
        case .ssh(let destination, let port, _):
            // The part before the @ is an account on that Mac, so Screen Sharing can fill it in.
            let user = destination.lastIndex(of: "@").map { String(destination[..<$0]) }
            try await open(Self.url(host: "127.0.0.1", port: localPort(destination, port, preferred: Self.localPort(for: connection.id)), user: user))
        }
    }

    func stop() {
        tunnel?.ssh.close()
        tunnel = nil
    }

    private func localPort(_ destination: String, _ port: UInt16?, preferred: UInt16) async throws -> UInt16 {
        if let tunnel, tunnel.destination == destination, tunnel.port == port, tunnel.ssh.isOpen { return tunnel.localPort }
        stop()
        let ssh = try SSHTunnel(destination: destination, port: port, agentPort: Self.port, localPort: preferred, executable: sshExecutable)
        let localPort = try await ssh.open()
        tunnel = (destination, port, ssh, localPort)
        return localPort
    }

    /// Always the same for a connection: Screen Sharing remembers passwords by address.
    static func localPort(for id: UUID) -> UInt16 { 47_900 + (UInt16(id.uuid.0) << 8 | UInt16(id.uuid.1)) % 1000 }

    static func url(host: String, port: UInt16? = nil, user: String? = nil) throws -> URL {
        var parts = URLComponents()
        parts.scheme = "vnc"
        parts.user = user
        parts.host = host.contains(":") ? "[\(host)]" : host
        parts.port = port.map(Int.init)
        guard let url = parts.url else { throw SSHTunnel.Failure(errorDescription: "“\(host)” isn't a valid address.") }
        return url
    }
}
