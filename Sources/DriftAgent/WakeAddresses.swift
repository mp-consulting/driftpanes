import Darwin
import DriftCore
import Foundation
import IOKit
import IOKit.network

/// The hardware addresses that wake this Mac. Never log them.
enum WakeAddresses {
    static var current: [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var interfaces: [WakeOnLAN.Interface] = []
        for item in sequence(first: list, next: { $0?.pointee.ifa_next }) {
            guard let item = item?.pointee, let address = item.ifa_addr else { continue }
            let name = String(cString: item.ifa_name)
            if !interfaces.contains(where: { $0.name == name }) {
                let isRunning = item.ifa_flags & UInt32(IFF_UP) != 0 && item.ifa_flags & UInt32(IFF_RUNNING) != 0
                interfaces.append(.init(name: name, isRunning: isRunning, hasIPAddress: false, addresses: []))
            }
            guard let index = interfaces.firstIndex(where: { $0.name == name }) else { continue }
            switch Int32(address.pointee.sa_family) {
            case AF_LINK: if let own = hardwareAddress(address) { interfaces[index].addresses.insert(own, at: 0) }
            case AF_INET, AF_INET6: interfaces[index].hasIPAddress = true
            default: break
            }
        }
        // Asked only for those that count: this runs with every status.
        for index in interfaces.indices where !WakeOnLAN.addresses(of: [interfaces[index]]).isEmpty {
            if let permanent = permanentAddress(of: interfaces[index].name) { interfaces[index].addresses.append(permanent) }
        }
        return WakeOnLAN.addresses(of: interfaces)
    }

    private static func hardwareAddress(_ address: UnsafeMutablePointer<sockaddr>) -> String? {
        let (start, length) = address.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { (Int($0.pointee.sdl_nlen), Int($0.pointee.sdl_alen)) }
        guard length == 6, let data = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data) else { return nil }
        // The name comes first. Both may go past the end of the struct.
        return WakeOnLAN.text([UInt8](UnsafeRawBufferPointer(start: UnsafeRawPointer(address) + data + start, count: length)))
    }

    /// macOS may use a private one for Wi-Fi.
    private static func permanentAddress(of name: String) -> String? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, name))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        let options = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        let data = IORegistryEntrySearchCFProperty(service, kIOServicePlane, kIOMACAddress as CFString, nil, options) as? Data
        return data.map { WakeOnLAN.text([UInt8]($0)) }
    }
}
