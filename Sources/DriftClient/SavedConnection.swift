import DriftCore
import Foundation
import Network

/// A remote Mac in the connection list. Stored with its pairing code in an owner-only file.
struct SavedConnection: Codable, Identifiable, Equatable {
    enum Route: Codable, Equatable {
        /// Found by name on the local network.
        case network(serviceName: String)
        case address(host: String, port: UInt16)
        /// `destination` is anything `ssh` accepts: a host, `user@host` or an alias from `~/.ssh/config`.
        /// Without a port, the SSH config decides.
        /// `agentPort` is where the agent listens on that Mac, if not on the default port.
        case ssh(destination: String, port: UInt16?, agentPort: UInt16? = nil)

        /// The way to someone else's agent on the same Mac. `nil` while it isn't running.
        func leading(to user: MacUser) -> Route? {
            guard let port = user.port else { return nil }
            switch self {
            case .network: return user.service.map { .network(serviceName: $0) }
            case .address(let host, _): return .address(host: host, port: port)
            case .ssh(let destination, let sshPort, _): return .ssh(destination: destination, port: sshPort, agentPort: port == Service.defaultPort ? nil : port)
            }
        }
    }

    var id = UUID()
    var name: String
    var route: Route
    struct Key: Codable, Equatable, Hashable {
        /// Of the connection that paired. Others to the same Mac share its key.
        var id: UUID
        var secret: Data
    }

    /// Whose windows these are, by the ID of the account there. `nil` until an agent has told.
    var userID: UInt32?
    /// The connection to the same Mac that this one was opened from, for someone else there. `nil` for one the user added.
    var mac: UUID?

    /// The connection of the user who was there first, for this one, too.
    var macID: UUID { mac ?? id }

    /// Whether a code from this user's agent is for this connection. One that hasn't been used yet doesn't say whose it is.
    func isFor(_ user: UInt32) -> Bool { userID == nil || userID == user }

    /// Typed by the user. Used up once there is a `key`.
    var code: String
    /// Belongs to this Mac only. The agent gives it in exchange for the code.
    var key: Key?
    /// `nil` in lists saved before there was a choice.
    var quality: StreamQuality?
    /// Black on the other Mac's own displays while connected. `nil` until the user chooses: then it is.
    var hidesScreen: Bool?
    var hearsApps: Bool?
    /// Its menu bar icons slide out at the top of the screen. `nil` until the user chooses: then they don't.
    var showsMenuBar: Bool?
    /// The same for its Dock, where this Mac's own is.
    var showsDock: Bool?
    /// What pops up there shows up here, too. `nil` until the user chooses: then it doesn't.
    var showsNotifications: Bool?
    /// Its display gets the shape of this Mac's while its whole screen is open here. `nil` until the user chooses: then it doesn't.
    var fitsScreen: Bool?
    /// A window that can't get as big there as the space a window manager gave it here is enlarged to fill it. `nil` until the user chooses: then it is.
    var fillsSpaces: Bool?
    /// Its login session gets a display as big as this Mac's screen while connected. `nil` until the user chooses: then it doesn't.
    var givesRoom: Bool?
    /// Its apps are folded away in the window list.
    var isCollapsed: Bool?
    /// `nil` only in lists saved before there were colors.
    var color: ConnectionColor?
    /// Around its windows, in that color. `nil` until the user chooses.
    var haloSize: HaloSize?
    /// Hardware addresses that wake the Mac, never to be logged. `nil` until an agent has told.
    var wakeAddresses: [String]?
    /// Where its agent last answered with the right key, for a Mac found by name: Screen Sharing goes there while no agent answers.
    var address: String?
    /// The windows open here when the connection ended, from back to front. The next one brings them back.
    var places: [WindowPlace]?

    /// `nil` if the code can't be one.
    var peerKey: PeerKey? { key.map { PeerKey(client: $0.id, secret: $0.secret) } ?? PairingCode(code)?.key }

    var halo: HaloStyle? { haloSize == .off ? nil : HaloStyle(color: color ?? .blue, size: haloSize ?? .medium) }

    var summary: String {
        switch route {
        case .network: "Local network"
        case .address(let host, let port): port == Service.defaultPort ? host : "\(host), port \(port)"
        case .ssh(let destination, let port, let agentPort):
            "SSH: \(destination)" + (port.map { ", port \($0)" } ?? "") + (agentPort.map { ", agent port \($0)" } ?? "")
        }
    }

    var symbol: String {
        switch route {
        case .network: "wifi"
        case .address: "network"
        case .ssh: "lock.shield"
        }
    }
}

extension StreamQuality {
    var title: String { self == .standard ? "Standard" : "High Performance" }
    var explanation: String { self == .standard ? "Works with most network conditions" : "Smoother and sharper, for fast networks only" }
}
