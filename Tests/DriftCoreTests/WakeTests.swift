import Foundation
import Testing
@testable import DriftCore

struct WakeTests {
    @Test func thePacketHasTheAddress16Times() throws {
        let packet = try #require(WakeOnLAN.packet(for: "3C:22:fb:01:02:03"))
        let address: [UInt8] = [0x3C, 0x22, 0xFB, 1, 2, 3]
        #expect(packet.count == 102 && packet.prefix(6) == Data(repeating: 0xFF, count: 6))
        #expect((0..<16).allSatisfy { Array(packet[(6 + $0 * 6)..<(12 + $0 * 6)]) == address })
    }

    @Test(arguments: ["", "3c:22:fb:01:02", "3c:22:fb:01:02:03:04", "3c:22:fb:01:02:zz", "3c:22:fb:01:02:+3", "3c:22:fb::02:03", "3c22fb010203",
                      "ff:ff:ff:ff:ff:ff", "01:00:5e:00:00:01", "33:33:00:00:00:01", "00:00:00:00:00:00"])
    func refusesWhatIsNotOneDevice(address: String) {
        #expect(WakeOnLAN.packet(for: address) == nil && WakeOnLAN.valid([address]).isEmpty)
    }

    @Test func takesOnlyInterfacesThatCanBeReached() {
        func interface(_ name: String, _ addresses: String..., isRunning: Bool = true, hasIPAddress: Bool = true) -> WakeOnLAN.Interface {
            .init(name: name, isRunning: isRunning, hasIPAddress: hasIPAddress, addresses: addresses)
        }
        #expect(WakeOnLAN.addresses(of: [
            interface("lo0"), interface("en0", "3E:00:00:00:00:01", "3c:00:00:00:00:01"), interface("en1", "3c:00:00:00:00:02", "3c:00:00:00:00:02"),
            interface("en2", "3c:00:00:00:00:03", isRunning: false), interface("en3", "3c:00:00:00:00:04", hasIPAddress: false),
            interface("bridge0", "3c:00:00:00:00:05"), interface("awdl0", "3c:00:00:00:00:06"), interface("llw0", "3c:00:00:00:00:07"), interface("utun4"),
        ]) == ["3e:00:00:00:00:01", "3c:00:00:00:00:01", "3c:00:00:00:00:02"])
    }

    @Test func aLongListIsCut() {
        #expect(WakeOnLAN.valid((0..<100).map { WakeOnLAN.text([0, 0, 0, 0, 1, $0]) }).count == 8)
    }
}
