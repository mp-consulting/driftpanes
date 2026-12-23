import Darwin
import Foundation

/// Sends the packets that wake a Mac to everyone on the local networks. Whether one arrived can't be told, so failures are quiet.
nonisolated enum WakeSender {
    static func send(_ packets: [Data]) {
        let descriptor = socket(AF_INET, SOCK_DGRAM, 0)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        var isOn: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_BROADCAST, &isOn, socklen_t(MemoryLayout<Int32>.size))
        for address in broadcastAddresses() {
            var target = sockaddr_in()
            target.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            target.sin_family = sa_family_t(AF_INET)
            target.sin_port = UInt16(9).bigEndian
            target.sin_addr.s_addr = address
            for packet in packets {
                _ = withUnsafePointer(to: &target) { target in
                    target.withMemoryRebound(to: sockaddr.self, capacity: 1) { target in
                        packet.withUnsafeBytes { sendto(descriptor, $0.baseAddress, $0.count, 0, target, socklen_t(MemoryLayout<sockaddr_in>.size)) }
                    }
                }
            }
        }
    }

    /// Of each network this Mac is on, and the one for all of them.
    private static func broadcastAddresses() -> Set<in_addr_t> {
        var addresses: Set<in_addr_t> = [INADDR_BROADCAST.bigEndian], list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return addresses }
        defer { freeifaddrs(list) }
        for item in sequence(first: list, next: { $0?.pointee.ifa_next }) {
            // `ifa_dstaddr` is the broadcast address of interfaces that have one.
            guard let item = item?.pointee, item.ifa_addr?.pointee.sa_family == sa_family_t(AF_INET), let broadcast = item.ifa_dstaddr,
                  item.ifa_flags & UInt32(IFF_UP) != 0, item.ifa_flags & UInt32(IFF_BROADCAST) != 0 else { continue }
            addresses.insert(broadcast.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr })
        }
        return addresses
    }
}
