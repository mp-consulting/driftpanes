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
        case ssh(destination: String, port: UInt16?)
    }

    var id = UUID()
    var name: String
    var route: Route
    var code: String

    var summary: String {
        switch route {
        case .network: "Local network"
        case .address(let host, let port): port == Service.port.rawValue ? host : "\(host), port \(port)"
        case .ssh(let destination, let port): "SSH: \(destination)" + (port.map { ", port \($0)" } ?? "")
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
