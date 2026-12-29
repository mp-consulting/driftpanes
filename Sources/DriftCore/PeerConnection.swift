import Foundation
import Network
import os

/// Ordered packets over one encrypted connection. Video and sound go another way where the network allows it: straight to the
/// other Mac, in packets that don't wait for lost ones. Everything else needs every byte, and stays here.
public final class PeerConnection: Sendable {
    public enum Event: Sendable {
        case ready
        case packet(Packet)
        /// Always the last event. `nil` means a clean close.
        case closed(String?)
    }

    public let events: AsyncStream<Event>
    private let continuation: AsyncStream<Event>.Continuation
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "driftpane.connection", qos: .userInteractive)
    private struct Traffic {
        /// Not yet accepted by the network stack.
        var unsent = 0
        var sent: UInt64 = 0
        /// As far as the other side has confirmed. `nil` until it does.
        var confirmed: UInt64?
        var received: UInt64 = 0
        /// File contents that arrived but aren't written yet. The other side doesn't hear about them before.
        var unwritten: UInt64 = 0
        /// `nil` until the first one: the other side can't count what is under way before it.
        var receiptSent: UInt64?
        var lastArrival = ContinuousClock.now
        /// Older versions don't, so their silence means nothing.
        var answersPings = false
    }
    /// How much may arrive before it's confirmed.
    private static let receiptInterval = 16 * 1024
    private let traffic = OSAllocatedUnfairLock(initialState: Traffic())
    private let closed = OSAllocatedUnfairLock(initialState: false)
    private let hungUp = OSAllocatedUnfairLock(initialState: false)
    /// Whether the other side went away without having tried a key, like a client that only looks if its tunnel is open.
    public var leftWithoutTrying: Bool { hungUp.withLock { $0 } }
    private let refused = OSAllocatedUnfairLock(initialState: false)
    /// The other side is there, but didn't accept the key.
    public var wasRefused: Bool { refused.withLock { $0 } }
    private let kept = OSAllocatedUnfairLock(initialState: false)
    /// macOS didn't let this app onto the local network (`LocalNetwork.isDenied`).
    public var wasKeptFromLocalNetwork: Bool { kept.withLock { $0 } }

    /// The direct way. Only touched on `queue`, except `link` itself.
    private struct Direct {
        /// Whether to answer offers. Only the agent does.
        var answers = false
        var usesInternet = false
        /// The offer that is waiting for its answer.
        var offered: DirectLink?
        var offerID: UInt32 = 0
        var attempts = 0
        var order = VideoOrder()
        /// Came over the main connection, for the keyframe behind it.
        var formats: [UInt32: Packet] = [:]
    }
    nonisolated(unsafe) private var direct = Direct()
    private struct Media {
        var link: DirectLink?
        /// Counts the changes from one way to the other.
        var way = 0
        var numbers: [UInt32: UInt32] = [:]
    }
    private let media = OSAllocatedUnfairLock(initialState: Media())

    /// `answersDirectOffers`: lets the other side set up a direct way for video and sound.
    public init(_ connection: NWConnection, answersDirectOffers: Bool = false) {
        self.connection = connection
        direct.answers = answersDirectOffers
        (events, continuation) = AsyncStream.makeStream()
    }

    /// Bytes still on their way to the other side. The video path uses this to skip frames when the link is slow.
    /// The network stack only knows about its own buffers. An SSH tunnel has megabytes more, so the other side confirms.
    public var unsentBytes: Int {
        traffic.withLock { traffic in
            guard let confirmed = traffic.confirmed, confirmed <= traffic.sent else { return traffic.unsent }
            return max(traffic.unsent, Int(clamping: traffic.sent - confirmed))
        }
    }

    /// The answer ends the `silence`.
    public func ping() { send(.ping) }

    /// How long nothing has arrived. `nil` for a version that doesn't answer pings: it may just have nothing to say.
    public var silence: Duration? { traffic.withLock { $0.answersPings ? .now - $0.lastArrival : nil } }

    /// Where the other side is, once connected.
    public var remoteEndpoint: NWEndpoint? { connection.currentPath?.remoteEndpoint }

    public var isClosed: Bool { closed.withLock { $0 } }

    public func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                continuation.yield(.ready)
                receiveHeader()
            // Waiting covers "refused" and "no route". Report it rather than retry silently.
            case .waiting(let error), .failed(let error):
                if LocalNetwork.isDenied(error, reason: connection.currentPath?.unsatisfiedReason) { kept.withLock { $0 = true } }
                switch error {
                case .posix, .tls(errSSLClosedNoNotify), .tls(errSSLClosedAbort): hungUp.withLock { $0 = true }
                case .tls: refused.withLock { $0 = true }
                default: break
                }
                close(reason: error.localizedDescription)
            case .cancelled:
                close(reason: nil)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    public func send(_ message: AgentMessage) { send(.message(.agent(message))) }
    public func send(_ message: ClientMessage) { send(.message(.client(message))) }
    public func send(_ message: SharedMessage) { send(.message(.shared(message))) }
    func send(_ message: LinkMessage) { send(.message(.link(message))) }

    public func send(_ packet: Packet) {
        switch packet {
        case .video, .sound: sendMedia([packet])
        case .message, .file: sendInOrder(packet)
        }
    }

    // MARK: Video and sound

    /// Whether video and sound currently go straight to the other Mac.
    public var isDirect: Bool { media.withLock { $0.link }?.isUsable == true }
    /// How the direct way is doing, for people.
    public var directSummary: String? { media.withLock { $0.link }.flatMap { $0.isUsable ? $0.summary : nil } }
    /// Changes whenever video starts going another way. The first frame after that has to be a keyframe.
    public var mediaWay: Int { media.withLock { $0.way } }

    /// Whether a new frame would get there without much waiting. If not, it's better to leave it out.
    public func takesVideo(_ quality: StreamQuality) -> Bool {
        if let link = media.withLock({ $0.link }), link.isUsable { return link.delay < 0.03 }
        return unsentBytes < quality.backlogLimit
    }

    public var takesSound: Bool { isDirect || unsentBytes < Backlog.sound }
    public var takesMicrophone: Bool {
        if let link = media.withLock({ $0.link }), link.isUsable { return link.delay < 0.3 }
        return unsentBytes < Backlog.microphone
    }

    /// What belongs together: a frame, with the format it needs before it.
    public func sendMedia(_ packets: [Packet]) {
        var lane = DirectChannel.soundLane, isKey = false
        let packets = packets.map { packet in
            guard case .video(var frame) = packet else { return packet }
            (lane, isKey) = (frame.windowID, frame.isKeyframe)
            frame.number = media.withLock { [id = frame.windowID] media in
                media.numbers[id, default: 0] += 1
                return media.numbers[id]!
            }
            return .video(frame)
        }
        if let link = media.withLock({ $0.link }), link.isUsable, let data = try? packets.map(Wire.encode).reduce(Data(), +), data.count <= DirectChannel.largestUnit {
            link.send(data, lane: lane, isKey: isKey)
        } else {
            packets.forEach(sendInOrder)
        }
    }

    /// Looks for a direct way for video and sound, now and again whenever there is none. `usesInternet` is for a Mac that isn't on
    /// this network: both sides then ask a public server for their address.
    public func lookForDirectWay(usesInternet: Bool) {
        queue.async { [self] in
            direct.usesInternet = usesInternet
            offerDirectWay()
        }
    }

    private func offerDirectWay() {
        guard !isClosed else { return }
        // Longer each time: a network that doesn't allow it rarely changes its mind.
        queue.asyncAfter(deadline: .now() + .seconds(min(20 << min(direct.attempts, 4), 300))) { [weak self] in self?.offerDirectWay() }
        guard !isDirect else { return direct.attempts = 0 }
        direct.attempts += 1
        direct.offerID += 1
        openLink(id: direct.offerID, isAnswer: false, usesInternet: direct.usesInternet) { [weak self] link in
            guard let self, !isClosed else { return link.close() }
            direct.offered?.close()
            direct.offered = link
            send(.direct(link.offer))
        }
    }

    private func take(_ offer: DirectOffer) {
        if offer.isAnswer {
            guard let link = direct.offered, link.offer.id == offer.id else { return }
            direct.offered = nil
            use(link)
            link.connect(to: offer)
        } else if direct.answers {
            openLink(id: offer.id, isAnswer: true, usesInternet: offer.usesInternet) { [weak self] link in
                guard let self, !isClosed else { return link.close() }
                send(.direct(link.offer))
                use(link)
                link.connect(to: offer)
            }
        }
    }

    private func openLink(id: UInt32, isAnswer: Bool, usesInternet: Bool, then: @escaping (DirectLink) -> Void) {
        DirectLink.open(id: id, isAnswer: isAnswer, usesInternet: usesInternet, queue: queue, onUnit: { [weak self] in self?.takeUnit($0) },
                        onChange: { [weak self] _ in self?.media.withLock { $0.way += 1 } }, then: then)
    }

    private func use(_ link: DirectLink?) {
        media.withLock { media in
            defer { media.link = link }
            return media.link
        }?.close()
    }

    /// For tests.
    func dropDirectWay() { queue.async { [self] in use(nil) } }

    /// What `sendMedia` put together.
    private func takeUnit(_ data: Data) {
        var packets: [Packet] = [], rest = data[...]
        while rest.count >= Wire.headerSize, let header = try? Wire.decodeHeader(rest.prefix(Wire.headerSize)), rest.count >= Wire.headerSize + header.length {
            let body = Data(rest.dropFirst(Wire.headerSize).prefix(header.length))
            rest = rest.dropFirst(Wire.headerSize + header.length)
            if let kind = header.kind, let packet = try? Wire.decodeBody(body, kind: kind) { packets.append(packet) }
        }
        traffic.withLock { $0.lastArrival = .now }
        takeMedia(packets)
    }

    private func takeMedia(_ packets: [Packet]) {
        for case .video(let frame) in packets {
            switch direct.order.arrived(frame, at: ProcessInfo.processInfo.systemUptime) {
            case .show: break
            case .skip: return
            case .skipAndAsk: return send(.requestKeyframe(windowID: frame.windowID))
            }
        }
        for packet in packets { continuation.yield(.packet(packet)) }
    }

    // MARK: Everything else

    private func sendInOrder(_ packet: Packet) {
        let data: Data
        do { data = try Wire.encode(packet) } catch { return close(reason: "Encoding failed: \(error)") }
        traffic.withLock {
            $0.unsent += data.count
            $0.sent += UInt64(data.count)
        }
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            traffic.withLock { $0.unsent -= data.count }
            if let error { close(reason: error.localizedDescription) }
        })
    }

    public func close(reason: String? = nil) {
        closed.withLock { $0 = true }
        continuation.yield(.closed(reason))
        continuation.finish()
        connection.cancel()
        queue.async { [self] in
            use(nil)
            direct.offered?.close()
            direct.offered = nil
        }
    }

    /// Pending receives keep this object alive until the connection closes.
    private func receiveHeader() {
        receive(count: Wire.headerSize) { [self] data in
            let header = try Wire.decodeHeader(data)
            receive(count: header.length) { [self] body in
                let size = Wire.headerSize + body.count
                confirm(size, unwritten: header.kind == .file ? size : 0)
                do {
                    // What only a newer version knows is skipped. Framing is intact, so there's no reason to disconnect.
                    if let kind = header.kind { take(try Wire.decodeBody(body, kind: kind)) }
                } catch is DecodingError {}
                receiveHeader()
            }
        }
    }

    private func take(_ packet: Packet) {
        switch packet {
        case .message(.link(.received(let total))): traffic.withLock { $0.confirmed = total }
        // Not in line with the other messages: a slow click there is no slow network.
        case .message(.link(.ping)): send(.pong)
        case .message(.link(.pong)): traffic.withLock { $0.answersPings = true }
        case .message(.link(.direct(let offer))): take(offer)
        // Kept for its keyframe: that may turn out to be older than what came directly.
        case .message(.agent(.videoFormat(let id, _, _))): direct.formats[id] = packet
        case .video(let frame): takeMedia([frame.isKeyframe ? direct.formats.removeValue(forKey: frame.windowID) : nil, packet].compactMap { $0 })
        default: continuation.yield(.packet(packet))
        }
    }

    private func confirm(_ bytes: Int, unwritten: Int) {
        confirm { traffic in
            traffic.received += UInt64(bytes)
            traffic.unwritten += UInt64(unwritten)
            traffic.lastArrival = .now
        }
    }

    /// Whoever gets a `.file` packet calls this once it's written, or not needed. Without it the other side soon stops sending.
    public func handled(_ chunk: FileChunk) {
        confirm { $0.unwritten -= min($0.unwritten, UInt64(Wire.size(of: chunk))) }
    }

    private func confirm(after change: @Sendable (inout Traffic) -> Void) {
        let total = traffic.withLock { traffic -> UInt64? in
            change(&traffic)
            let done = traffic.received - traffic.unwritten
            let isDue = if let sent = traffic.receiptSent { done >= sent + UInt64(Self.receiptInterval) } else { traffic.received >= UInt64(Self.receiptInterval) }
            guard isDue else { return nil }
            traffic.receiptSent = done
            return done
        }
        if let total { send(.received(bytes: total)) }
    }

    private func receive(count: Int, then handle: @escaping @Sendable (Data) throws -> Void) {
        connection.receive(minimumIncompleteLength: count, maximumLength: count) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, data.count == count {
                do { try handle(data) } catch { close(reason: "Bad data from peer: \(error)") }
            } else {
                close(reason: isComplete ? nil : error?.localizedDescription)
            }
        }
    }
}
