import dnssd
import Foundation
import Network

/// macOS lets an app onto the local network only if its user allowed that, and says so in two ways.
public enum LocalNetwork {
    /// Where the user turns it on. Opening it asks nothing.
    public static let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!

    /// Whether a connection didn't get anywhere because macOS keeps this app from the local network. A name on the network isn't even looked up then;
    /// an address has no way there. `reason` is the path's own.
    public static func isDenied(_ error: NWError, reason: NWPath.UnsatisfiedReason?) -> Bool {
        if reason == .localNetworkDenied { return true }
        if case .dns(let code) = error { return code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) }
        return false
    }

    public static let explanation = "macOS keeps Driftpanes from the local network. Turn it on for Driftpanes in System Settings → Privacy & Security → Local Network. If it's on already, turn it off and on again."
}
