import Foundation
import Network
import os

/// Ordered packets over one encrypted connection.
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
        var receiptSent: UInt64 = 0
        var lastArrival = ContinuousClock.now
        /// Older versions don't, so their silence means nothing.
        var answersPings = false
    }
    /// How much may arrive before it's confirmed.
    private static let receiptInterval = 16 * 1024
    private let traffic = OSAllocatedUnfairLock(initialState: Traffic())
    private let closed = OSAllocatedUnfairLock(initialState: false)

    public init(_ connection: NWConnection) {
        self.connection = connection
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
                close(reason: error.localizedDescription)
            case .cancelled:
                close(reason: nil)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    public func send(_ message: Message) { send(.message(message)) }

    public func send(_ packet: Packet) {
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
    }

    /// Pending receives keep this object alive until the connection closes.
    private func receiveHeader() {
        receive(count: Wire.headerSize) { [self] data in
            let header = try Wire.decodeHeader(data)
            receive(count: header.length) { [self] body in
                confirm(Wire.headerSize + body.count)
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
        case .message(.received(let total)): traffic.withLock { $0.confirmed = total }
        // Not in line with the other messages: a slow click there is no slow network.
        case .message(.ping): send(.pong)
        case .message(.pong): traffic.withLock { $0.answersPings = true }
        default: continuation.yield(.packet(packet))
        }
    }

    private func confirm(_ bytes: Int) {
        let total = traffic.withLock { traffic -> UInt64? in
            traffic.received += UInt64(bytes)
            traffic.lastArrival = .now
            guard traffic.received - traffic.receiptSent >= Self.receiptInterval else { return nil }
            traffic.receiptSent = traffic.received
            return traffic.received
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
