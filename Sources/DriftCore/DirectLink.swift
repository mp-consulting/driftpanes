import CryptoKit
import Darwin
import Foundation
import os

/// What both sides need to reach each other without the tunnel. Goes over the paired, encrypted connection.
public struct DirectOffer: Codable, Sendable, Equatable {
    /// The answer carries the number of the offer.
    var id: UInt32
    var isAnswer: Bool
    /// Curve25519, new every time.
    var key: Data
    var addresses: [DirectAddress]
    /// Whether to ask a public server for the address this Mac has on the internet. Not needed on a local network.
    var usesInternet: Bool
}

/// An IPv4 address and a UDP port.
struct DirectAddress: Codable, Sendable, Hashable {
    var host: String
    var port: UInt16

    fileprivate init?(_ address: sockaddr_in) {
        guard address.sin_family == sa_family_t(AF_INET) else { return nil }
        let bytes = UInt32(bigEndian: address.sin_addr.s_addr)
        host = stride(from: 24, through: 0, by: -8).map { String(bytes >> UInt32($0) & 0xFF) }.joined(separator: ".")
        port = UInt16(bigEndian: address.sin_port)
    }

    init(host: String, port: UInt16) { (self.host, self.port) = (host, port) }

    /// `nil` for what no Mac has: other addresses would reach many at once, or none.
    fileprivate var socketAddress: sockaddr_in? {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard port > 0, inet_pton(AF_INET, host, &address.sin_addr) == 1 else { return nil }
        let first = UInt32(bigEndian: address.sin_addr.s_addr) >> 24
        return (1..<224).contains(first) ? address : nil
    }

    /// This Mac's own addresses.
    fileprivate static func local(port: UInt16, withLoopback: Bool) -> [DirectAddress] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        return sequence(first: list, next: { $0?.pointee.ifa_next }).compactMap { item in
            guard let item = item?.pointee, let raw = item.ifa_addr, raw.pointee.sa_family == sa_family_t(AF_INET),
                  item.ifa_flags & UInt32(IFF_UP) != 0, withLoopback || item.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { return nil }
            var address = raw.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
            address.sin_port = port.bigEndian
            return DirectAddress(address)
        }
    }
}

/// Seals packets, with a key for each direction, and opens each one only once.
struct DirectSeal {
    private let sending: SymmetricKey
    private let receiving: SymmetricKey
    private var sent: UInt64 = 0
    private var highest: UInt64 = 0
    /// The packets before `highest` that arrived, one bit each.
    private var seen = [UInt64](repeating: 0, count: 32)

    init(own: Curve25519.KeyAgreement.PrivateKey, other: Data, offer: DirectOffer) throws {
        let secret = try own.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: other))
        let mine = own.publicKey.rawRepresentation
        // Both sides have to arrive at the same two keys.
        let (first, second) = offer.isAnswer ? (mine, other) : (other, mine)
        func key(_ direction: String) -> SymmetricKey {
            secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: first + second, sharedInfo: Data("driftpanes direct 1 \(direction)".utf8), outputByteCount: 32)
        }
        (sending, receiving) = offer.isAnswer ? (key("there"), key("back")) : (key("back"), key("there"))
    }

    private static func nonce(_ number: UInt64) -> AES.GCM.Nonce {
        var bytes = Data(count: 4)
        for shift in stride(from: 56, through: 0, by: -8) { bytes.append(UInt8(truncatingIfNeeded: number >> UInt64(shift))) }
        return try! AES.GCM.Nonce(data: bytes)
    }

    mutating func seal(_ packet: Data) throws -> Data {
        sent += 1
        let box = try AES.GCM.seal(packet, using: sending, nonce: Self.nonce(sent))
        // The number takes up the last eight bytes of the nonce.
        return Data(box.nonce).suffix(8) + box.ciphertext + box.tag
    }

    /// `nil` for anything that isn't from the other side, or was here before.
    mutating func open(_ data: Data) -> Data? {
        guard data.count > 24 else { return nil }
        let number = data.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let size = UInt64(seen.count * 64)
        guard number > 0, number > highest || highest - number < size else { return nil }
        if number <= highest, seen[Int(number % size / 64)] & 1 << (number % 64) != 0 { return nil }
        guard let box = try? AES.GCM.SealedBox(nonce: Self.nonce(number), ciphertext: data.dropFirst(8).dropLast(16), tag: data.suffix(16)),
              let packet = try? AES.GCM.open(box, using: receiving) else { return nil }
        if number > highest {
            for skipped in 1...min(number - highest, size) {
                let place = (highest + skipped) % size
                seen[Int(place / 64)] &= ~(1 << (place % 64))
            }
            highest = number
        }
        seen[Int(number % size / 64)] |= 1 << (number % 64)
        return packet
    }
}

/// A direct way between the two Macs for video and sound, next to the connection that carries everything else.
///
/// Both sides learn their public address and send packets to each other at the same time, which opens most routers.
///
/// Unchecked Sendable: all mutable state is only touched on `queue`, except `status`.
final class DirectLink: @unchecked Sendable {
    /// They tell a Mac its address on the internet, and see nothing else.
    private static let servers = [("stun.cloudflare.com", "3478"), ("stun.l.google.com", "19302")]
    private static let probe: UInt8 = 1, answer: UInt8 = 2
    /// As large as the largest packets, so a way that only takes smaller ones isn't used.
    private static let probeSize = 1150

    private struct Status {
        var isUsable = false
        /// Not taken over by `queue` yet.
        var incoming = 0
        var queued = 0.0
        var rate = 400_000.0
        /// From the probes, so the side that only receives knows it too.
        var roundTrip: Double?
    }

    /// Complete once `open` is done.
    private(set) var offer: DirectOffer
    private let queue: DispatchQueue
    private let onUnit: (Data) -> Void
    private let onChange: (Bool) -> Void
    private let status = OSAllocatedUnfairLock(initialState: Status())
    private let privateKey: Curve25519.KeyAgreement.PrivateKey
    private let descriptor: Int32
    private let source: DispatchSourceRead
    private var channel = DirectChannel()
    private var seal: DirectSeal?
    private var isClosed = false
    private var candidates: [DirectAddress] = []
    private var remote: DirectAddress?
    private var lastAnswer = -Double.infinity
    private var started = 0.0
    private var probing: DispatchSourceTimer?
    private var wakeUp: DispatchWorkItem?
    private var wakeTime = Double.infinity
    /// Questions to the servers, by their number.
    private var questions: Set<Data> = []
    private var onPublicAddress: ((DirectAddress?) -> Void)?

    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    /// Finds this side's addresses first, which takes up to two seconds, then hands over the link on `queue`.
    static func open(id: UInt32, isAnswer: Bool, usesInternet: Bool, queue: DispatchQueue, onUnit: @escaping (Data) -> Void,
                     onChange: @escaping (Bool) -> Void, then: @escaping (DirectLink) -> Void) {
        let descriptor = socket(AF_INET, SOCK_DGRAM, 0)
        guard descriptor >= 0 else { return }
        var address = sockaddr_in(), length = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_len = UInt8(length)
        let isBound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(descriptor, $0, length) == 0 && getsockname(descriptor, $0, &length) == 0 }
        }
        guard isBound, fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0 else {
            Darwin.close(descriptor)
            return
        }
        for (option, bytes) in [(SO_RCVBUF, 2_000_000), (SO_SNDBUF, 500_000)] {
            var size = Int32(bytes)
            setsockopt(descriptor, SOL_SOCKET, option, &size, socklen_t(MemoryLayout<Int32>.size))
        }
        let port = UInt16(bigEndian: address.sin_port), key = Curve25519.KeyAgreement.PrivateKey()
        let link = DirectLink(offer: DirectOffer(id: id, isAnswer: isAnswer, key: key.publicKey.rawRepresentation,
                                                 addresses: DirectAddress.local(port: port, withLoopback: !usesInternet), usesInternet: usesInternet),
                              key: key, descriptor: descriptor, queue: queue, onUnit: onUnit, onChange: onChange)
        guard usesInternet else { return then(link) }
        link.findPublicAddress { found in
            if let found { link.offer.addresses.insert(found, at: 0) }
            then(link)
        }
    }

    private init(offer: DirectOffer, key: Curve25519.KeyAgreement.PrivateKey, descriptor: Int32, queue: DispatchQueue,
                 onUnit: @escaping (Data) -> Void, onChange: @escaping (Bool) -> Void) {
        (self.offer, privateKey, self.descriptor, self.queue, self.onUnit, self.onChange) = (offer, key, descriptor, queue, onUnit, onChange)
        source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler { [weak self] in self?.readAll() }
        source.setCancelHandler { Darwin.close(descriptor) }
        source.resume()
    }

    // MARK: From any thread

    var isUsable: Bool { status.withLock { $0.isUsable } }

    /// How long the next frame would wait before it's sent, in seconds.
    var delay: Double { status.withLock { $0.queued + Double($0.incoming) / $0.rate } }

    var summary: String {
        status.withLock { "\(Int(($0.roundTrip ?? 0) * 1000)) ms round trip" }
    }

    func send(_ unit: Data, lane: UInt32, isKey: Bool) {
        status.withLock { $0.incoming += unit.count }
        queue.async { [self] in
            channel.send(unit, lane: lane, isKey: isKey, at: Self.now)
            status.withLock { $0.incoming -= unit.count }
            pump()
        }
    }

    // MARK: On the queue

    /// Starts sending to where the other side may be.
    func connect(to other: DirectOffer) {
        guard !isClosed, seal == nil, let seal = try? DirectSeal(own: privateKey, other: other.key, offer: offer) else { return }
        self.seal = seal
        candidates = Array(other.addresses.prefix(12))
        started = Self.now
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(200), leeway: .milliseconds(10))
        timer.setEventHandler { [weak self] in self?.look() }
        timer.resume()
        probing = timer
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        probing?.cancel()
        wakeUp?.cancel()
        source.cancel()
        setUsable(false)
    }

    private func setUsable(_ isUsable: Bool) {
        let changed = status.withLock { status in
            defer { status.isUsable = isUsable }
            return status.isUsable != isUsable
        }
        if changed { onChange(isUsable) }
    }

    /// Asks everywhere until one way answers, then only checks that one. Silence means it's gone, and the search starts over.
    private func look() {
        let now = Self.now, isAnswered = now - lastAnswer < 1.3
        setUsable(isAnswered)
        if !isAnswered { remote = nil }
        // Most routers forget soon, and the other side starts over at some point anyway.
        guard isAnswered || now - max(started, lastAnswer) < 15 else { return }
        var packet = Data([Self.probe])
        withUnsafeBytes(of: now.bitPattern.bigEndian) { packet.append(contentsOf: $0) }
        if !isAnswered { packet.append(Data(count: Self.probeSize - packet.count)) }
        for address in remote.map({ [$0] }) ?? candidates { send(packet, to: address) }
        pump()
    }

    private func readAll() {
        var buffer = [UInt8](repeating: 0, count: 2048)
        while !isClosed {
            var address = sockaddr_in(), length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(descriptor, &buffer, buffer.count, 0, $0, &length) }
            }
            guard count > 0, let sender = DirectAddress(address) else { break }
            handle(Data(buffer.prefix(count)), from: sender)
        }
        pump()
    }

    private func handle(_ data: Data, from sender: DirectAddress) {
        if onPublicAddress != nil { return readPublicAddress(data) }
        guard let packet = seal?.open(data), let kind = packet.first else { return }
        switch kind {
        case Self.probe:
            // Routers may give the other side another port than it knows of.
            if !candidates.contains(sender), candidates.count < 24 { candidates.append(sender) }
            var answer = packet
            answer[answer.startIndex] = Self.answer
            send(answer, to: sender)
        case Self.answer:
            guard packet.count >= 9 else { return }
            let time = Double(bitPattern: packet.dropFirst().prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
            guard time <= Self.now, Self.now - time < 5 else { return }
            if remote == nil { remote = sender }
            guard remote == sender else { return }
            lastAnswer = Self.now
            let taken = lastAnswer - time
            status.withLock { $0.roundTrip = $0.roundTrip.map { $0 + (taken - $0) / 8 } ?? taken }
            setUsable(true)
        default:
            for unit in channel.receive(packet, at: Self.now) { onUnit(unit) }
        }
    }

    /// Sends what may go now, and comes back for the rest.
    private func pump() {
        guard !isClosed, seal != nil else { return }
        let now = Self.now
        for unit in channel.giveUp(at: now) { onUnit(unit) }
        if let remote { while let packet = channel.nextPacket(at: now) { send(packet, to: remote) } }
        let (delay, pace) = (channel.delay, channel.pace)
        status.withLock { ($0.queued, $0.rate) = (delay, pace.rate) }
        guard remote != nil, let next = channel.nextTime(after: now) else { return }
        // One that comes earlier does as well.
        guard next < wakeTime || wakeTime <= now else { return }
        wakeUp?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.wakeTime = .infinity
            self?.pump()
        }
        (wakeUp, wakeTime) = (work, next)
        queue.asyncAfter(deadline: .now() + max(next - now, 0.0005), execute: work)
    }

    private func send(_ packet: Data, to address: DirectAddress) {
        guard let data = try? seal?.seal(packet) else { return }
        sendRaw(data, to: address)
    }

    private func sendRaw(_ data: Data, to address: DirectAddress) {
        guard var target = address.socketAddress else { return }
        _ = data.withUnsafeBytes { bytes in
            withUnsafePointer(to: &target) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(descriptor, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    // MARK: This Mac's address on the internet (STUN, RFC 8489)

    private func findPublicAddress(_ then: @escaping (DirectAddress?) -> Void) {
        onPublicAddress = then
        // Looking up names blocks.
        DispatchQueue.global().async { [self] in
            for (host, port) in Self.servers {
                guard let server = Self.resolve(host, port) else { continue }
                queue.async { [self] in for wait in [0, 300, 900] { queue.asyncAfter(deadline: .now() + .milliseconds(wait)) { [self] in ask(server) } } }
            }
        }
        queue.asyncAfter(deadline: .now() + 2) { [self] in foundPublicAddress(nil) }
    }

    private func foundPublicAddress(_ address: DirectAddress?) {
        let then = onPublicAddress
        onPublicAddress = nil
        then?(address)
    }

    private static func resolve(_ host: String, _ port: String) -> DirectAddress? {
        var hints = addrinfo(), list: UnsafeMutablePointer<addrinfo>?
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_DGRAM
        guard getaddrinfo(host, port, &hints, &list) == 0, let list else { return nil }
        defer { freeaddrinfo(list) }
        return list.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { DirectAddress($0.pointee) }
    }

    private func ask(_ server: DirectAddress) {
        guard onPublicAddress != nil, !isClosed else { return }
        let number = Data((0..<12).map { _ in UInt8.random(in: 0...255) })
        questions.insert(number)
        sendRaw(Data([0, 1, 0, 0]) + Self.cookie + number, to: server)
    }

    private static let cookie = Data([0x21, 0x12, 0xA4, 0x42])

    private func readPublicAddress(_ data: Data) {
        guard data.count >= 20, questions.contains(Data(data[8..<20])), let address = Self.publicAddress(in: data) else { return }
        foundPublicAddress(address)
    }

    /// From a server's answer.
    static func publicAddress(in data: Data) -> DirectAddress? {
        let data = Data(data)
        guard data.count >= 20, data[0] == 1, data[1] == 1, data[4..<8] == cookie else { return nil }
        var index = 20
        while index + 4 <= data.count {
            let kind = Int(data[index]) << 8 | Int(data[index + 1]), length = Int(data[index + 2]) << 8 | Int(data[index + 3])
            guard index + 4 + length <= data.count else { return nil }
            // XOR-MAPPED-ADDRESS, IPv4.
            if kind == 0x20, length == 8, data[index + 5] == 1 {
                let port = (UInt16(data[index + 6]) << 8 | UInt16(data[index + 7])) ^ 0x2112
                let host = (0..<4).map { String(data[index + 8 + $0] ^ cookie[cookie.startIndex + $0]) }.joined(separator: ".")
                return DirectAddress(host: host, port: port)
            }
            index += 4 + (length + 3) / 4 * 4
        }
        return nil
    }
}
