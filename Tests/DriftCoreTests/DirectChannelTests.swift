import Foundation
import Testing
@testable import DriftCore

/// Two channels with a made-up network between them: slow, narrow and losing packets, but the same in every run.
private struct Network {
    var delay = 0.0375
    /// Bytes per second. What doesn't fit waits, and is dropped once a quarter of a second is waiting.
    var width = 2_000_000.0
    var loss = 0.0
    var isDown: ClosedRange<Double>?

    var sender = DirectChannel()
    var receiver = DirectChannel()
    private var random = Generator()
    private var onTheWay: [(time: Double, packet: Data, toReceiver: Bool)] = []
    private var busyUntil = 0.0
    private(set) var now = 1.0
    private(set) var packets = 0
    private(set) var arrivals: [(time: Double, data: Data)] = []

    init(width: Double = 2_000_000, loss: Double = 0, isDown: ClosedRange<Double>? = nil) {
        (self.width, self.loss, self.isDown) = (width, loss, isDown)
    }

    struct Generator: RandomNumberGenerator {
        var state: UInt64 = 42
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ state >> 29
        }
    }

    mutating func run(for seconds: Double, step: (inout Network) -> Void = { _ in }) {
        let end = now + seconds
        while now < end {
            step(&self)
            while let packet = sender.nextPacket(at: now) { put(packet, toReceiver: true) }
            while let packet = receiver.nextPacket(at: now) { put(packet, toReceiver: false) }
            now += 0.001
            for item in onTheWay where item.time <= now {
                if item.toReceiver {
                    for data in receiver.receive(item.packet, at: now) { arrivals.append((now, data)) }
                } else {
                    _ = sender.receive(item.packet, at: now)
                }
            }
            onTheWay.removeAll { $0.time <= now }
            for data in receiver.giveUp(at: now) { arrivals.append((now, data)) }
        }
    }

    private mutating func put(_ packet: Data, toReceiver: Bool) {
        packets += 1
        if isDown?.contains(now) == true || Double.random(in: 0..<1, using: &random) < loss { return }
        if toReceiver {
            guard busyUntil - now < 0.25 else { return }
            busyUntil = max(busyUntil, now) + Double(packet.count) / width
            onTheWay.append((busyUntil + delay, packet, true))
        } else {
            onTheWay.append((now + delay, packet, false))
        }
    }
}

struct DirectChannelTests {
    /// The number and the time it was sent, padded with something that isn't the same everywhere.
    private func frame(_ number: Int, size: Int, at time: Double) -> Data {
        var data = Data()
        data.append(bigEndian: UInt32(number))
        data.append(bigEndian: UInt32(time * 1000))
        for index in 8..<max(size, 9) { data.append(UInt8(truncatingIfNeeded: index &* 31 &+ number)) }
        return data
    }

    /// 30 frames a second for some seconds. Returns how late each one that arrived was, in milliseconds.
    private func delays(_ network: inout Network, seconds: Double = 10, size: Int = 12_000, skipsWhenBusy: Bool = false) -> (sent: Int, late: [Double]) {
        var number = 0, next = network.now
        network.run(for: seconds) { network in
            guard network.now >= next else { return }
            next += 1.0 / 30
            if skipsWhenBusy, network.sender.delay > 0.03 { return }
            network.sender.send(frame(number, size: size, at: network.now), lane: 7, at: network.now)
            number += 1
        }
        network.run(for: 1.5)
        var last = -1
        let late = network.arrivals.map { arrival in
            let index = Int(arrival.data.readUInt32()), sent = Double(arrival.data.dropFirst(4).readUInt32())
            #expect(index > last && arrival.data == frame(index, size: size, at: (sent + 0.5) / 1000))
            last = index
            return arrival.time * 1000 - sent
        }
        return (number, late.sorted())
    }

    @Test(arguments: [1, 1100, 1101, 11_000, 11_001, 250_000, 1_500_000]) func bringsUnitsAcrossWhole(size: Int) {
        var network = Network()
        let data = frame(3, size: size, at: 1)
        network.sender.send(data, lane: 7, at: network.now)
        network.run(for: 4)
        #expect(network.arrivals.map(\.data) == [data])
    }

    /// The first picture of a window, before the speed is known.
    @Test func bringsALargePictureAcrossABadNetwork() {
        var network = Network(width: 400_000, loss: 0.03)
        let data = frame(3, size: 600_000, at: 1)
        network.sender.send(data, lane: 7, isKey: true, at: network.now)
        network.run(for: 6)
        #expect(network.arrivals.map(\.data) == [data])
    }

    @Test func repairsWhatGetsLost() {
        var network = Network(loss: 0.02)
        let result = delays(&network)
        #expect(result.late.count == result.sent)
        // Half a round trip and the sending itself. Repairs from the extra fragments take no longer.
        #expect(result.late[result.late.count * 9 / 10] < 80)
        #expect(result.late.last! < 350)
    }

    @Test func survivesHeavyLoss() {
        var network = Network(loss: 0.1)
        let result = delays(&network)
        #expect(result.late.count >= result.sent * 95 / 100)
        #expect(result.late[result.late.count / 2] < 150)
    }

    /// Three times what fits. Skipping frames has to be enough: nothing may pile up.
    @Test func staysWithinWhatTheNetworkTakes() {
        var network = Network(width: 300_000)
        let result = delays(&network, seconds: 20, size: 30_000, skipsWhenBusy: true)
        #expect(result.late.count >= result.sent * 9 / 10, "\(result.late.count) of \(result.sent)")
        // Skips the start, which has to find the limit first.
        let settled = network.arrivals.filter { $0.time > 6 }.map { $0.time * 1000 - Double($0.data.dropFirst(4).readUInt32()) }.sorted()
        #expect(settled[settled.count / 2] < 300)
        #expect(settled.last! < 600)
        // And most of it is used.
        #expect(Double(settled.count * 30_000) / 15 > 300_000 * 0.55)
    }

    @Test func usesAFastNetwork() {
        var network = Network(width: 4_000_000)
        let result = delays(&network, size: 60_000, skipsWhenBusy: true)
        #expect(result.sent > 280)
        #expect(result.late[result.late.count / 2] < 100)
    }

    @Test func goesOnAfterAnInterruption() throws {
        var network = Network(isDown: 3...4)
        let result = delays(&network)
        #expect(result.late.count < result.sent)
        let first = try #require(network.arrivals.first { $0.time > 4 })
        #expect(first.time < 4.6)
        #expect(network.arrivals.last!.data.readUInt32() == UInt32(result.sent - 1))
    }

    /// Nothing before it is needed to go on.
    @Test func aKeyframeDoesNotWait() {
        var sender = DirectChannel(), receiver = DirectChannel()
        sender.send(Data([1]), lane: 7, at: 0)
        while sender.nextPacket(at: 0) != nil {}
        sender.send(Data([2]), lane: 7, isKey: true, at: 0)
        var arrived: [Data] = []
        while let packet = sender.nextPacket(at: 0.01) { arrived += receiver.receive(packet, at: 0.05) }
        #expect(arrived == [Data([2])])
    }

    @Test func lanesDoNotWaitForEachOther() {
        var sender = DirectChannel(), receiver = DirectChannel()
        sender.send(Data([1]), lane: 7, at: 0)
        while sender.nextPacket(at: 0) != nil {}
        for value: UInt8 in [2, 3] { sender.send(Data([value]), lane: value == 2 ? 7 : DirectChannel.soundLane, at: 0) }
        var arrived: [Data] = []
        while let packet = sender.nextPacket(at: 0.01) { arrived += receiver.receive(packet, at: 0.05) }
        #expect(arrived == [Data([3])])
        #expect(receiver.giveUp(at: 0.2).isEmpty)
        #expect(receiver.giveUp(at: 0.5) == [Data([2])])
    }

    @Test func survivesNonsense() {
        var channel = DirectChannel(), random = Network.Generator()
        for length in 0..<200 {
            for kind: UInt8 in [0, 3, 4, 9] {
                let packet = Data([kind] + (0..<length).map { _ in UInt8.random(in: 0...255, using: &random) })
                _ = channel.receive(packet, at: 1)
                _ = channel.receive(Data([kind] + [UInt8](repeating: 0xFF, count: length)), at: 1)
            }
        }
        _ = channel.giveUp(at: 5)
    }
}
