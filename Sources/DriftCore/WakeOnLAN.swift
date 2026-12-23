import Foundation

/// What wakes a sleeping Mac over the local network: a packet with its hardware address 16 times.
public enum WakeOnLAN {
    /// A network interface of the Mac that is to be woken later.
    public struct Interface: Sendable, Equatable {
        public var name: String
        /// Up and running.
        public var isRunning: Bool
        /// Interfaces without a cable say they're running too, but have no IP address.
        public var hasIPAddress: Bool
        /// The one in use, which may be a private Wi-Fi address, and the one it was made with.
        public var addresses: [String]

        public init(name: String, isRunning: Bool, hasIPAddress: Bool, addresses: [String]) {
            self.name = name
            self.isRunning = isRunning
            self.hasIPAddress = hasIPAddress
            self.addresses = addresses
        }
    }

    /// Of Ethernet and Wi-Fi, each once. Bridges, tunnels and AirDrop have other names.
    public static func addresses(of interfaces: [Interface]) -> [String] {
        valid(interfaces.filter { $0.name.hasPrefix("en") && $0.isRunning && $0.hasIPAddress }.flatMap(\.addresses))
    }

    /// Each once and written the same way. The list may come from another Mac, so it doesn't get long.
    public static func valid(_ addresses: [String]) -> [String] {
        var known: [String] = []
        for address in addresses.compactMap(bytes).map(text) where !known.contains(address) { known.append(address) }
        return Array(known.prefix(8))
    }

    public static func text(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined(separator: ":") }

    /// `nil` if the address is malformed, or not that of a single device.
    public static func packet(for address: String) -> Data? {
        bytes(address).map { Data(repeating: 0xFF, count: 6) + Array(repeating: $0, count: 16).joined() }
    }

    private static func bytes(_ address: String) -> [UInt8]? {
        let parts = address.split(separator: ":", omittingEmptySubsequences: false)
        let bytes = parts.compactMap { $0.count == 2 && $0.allSatisfy(\.isHexDigit) ? UInt8($0, radix: 16) : nil }
        // The lowest bit of the first byte marks multicast and broadcast.
        guard parts.count == 6, bytes.count == 6, bytes[0] & 1 == 0, bytes.contains(where: { $0 != 0 }) else { return nil }
        return bytes
    }
}
