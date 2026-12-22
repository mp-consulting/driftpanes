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
    private let unsent = OSAllocatedUnfairLock(initialState: 0)
    private let closed = OSAllocatedUnfairLock(initialState: false)

    public init(_ connection: NWConnection) {
        self.connection = connection
        (events, continuation) = AsyncStream.makeStream()
    }

    /// Bytes handed to the network stack but not yet accepted by it.
    /// The video path uses this to skip frames when the link is slow.
    public var unsentBytes: Int { unsent.withLock { $0 } }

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
        unsent.withLock { $0 += data.count }
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            unsent.withLock { $0 -= data.count }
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
                do {
                    continuation.yield(.packet(try Wire.decodeBody(body, kind: header.kind)))
                } catch is DecodingError {
                    // A message only a newer version knows. Framing is intact, so skip it rather than disconnect.
                }
                receiveHeader()
            }
        }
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
