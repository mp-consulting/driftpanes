import Foundation
import Network
import Testing
@testable import DriftCore

@Suite(.timeLimit(.minutes(1)))
struct ConnectionTests {
    /// Runs a loopback agent that sends `reply` once the handshake succeeds.
    private func listen(code: PairingCode, reply: Message, before raw: Data = Data()) async throws -> (NWListener, NWEndpoint.Port) {
        let listener = try NWListener(using: code.networkParameters(), on: .any)
        listener.newConnectionHandler = { connection in
            let peer = PeerConnection(connection)
            peer.start()
            Task { for await event in peer.events { if case .ready = event {
                if !raw.isEmpty { connection.send(content: raw, completion: .idempotent) }
                peer.send(reply)
            } } }
        }
        let (states, continuation) = AsyncStream<NWListener.State>.makeStream()
        listener.stateUpdateHandler = { continuation.yield($0) }
        listener.start(queue: .global())
        for await state in states {
            if case .ready = state { break }
            if case .failed(let error) = state { throw error }
        }
        return (listener, try #require(listener.port))
    }

    private func firstMessage(port: NWEndpoint.Port, code: PairingCode) async -> Message? {
        let peer = PeerConnection(NWConnection(host: "127.0.0.1", port: port, using: code.networkParameters()))
        peer.start()
        defer { peer.close() }
        for await event in peer.events {
            if case .packet(.message(let message)) = event { return message }
        }
        return nil
    }

    @Test func matchingCodeConnects() async throws {
        let code = PairingCode.random()
        let (listener, port) = try await listen(code: code, reply: .clipboard(ClipboardContent(text: "hi")))
        defer { listener.cancel() }
        #expect(await firstMessage(port: port, code: code) == .clipboard(ClipboardContent(text: "hi")))
    }

    /// The network stack takes megabytes right away. Only the other side knows what arrived.
    @Test func knowsWhatIsStillUnderWay() async throws {
        let code = PairingCode.random()
        let listener = try NWListener(using: code.networkParameters(), on: .any)
        let (accepted, continuation) = AsyncStream<PeerConnection>.makeStream()
        listener.newConnectionHandler = { continuation.yield(PeerConnection($0)) }
        let (states, state) = AsyncStream<NWListener.State>.makeStream()
        listener.stateUpdateHandler = { state.yield($0) }
        listener.start(queue: .global())
        defer { listener.cancel() }
        for await state in states { if case .ready = state { break } }
        let sender = PeerConnection(NWConnection(host: "127.0.0.1", port: try #require(listener.port), using: code.networkParameters()))
        sender.start()
        defer { sender.close() }
        var peers = accepted.makeAsyncIterator()
        let receiver = try #require(await peers.next())
        receiver.start()
        for await event in sender.events { if case .ready = event { break } }
        // Answered without anyone here reading the messages.
        #expect(sender.silence == nil)
        let asked = ContinuousClock.now
        sender.send(.ping)
        for _ in 0..<2000 where sender.silence == nil { try await Task.sleep(for: .milliseconds(10)) }
        // Counted from the answer, however slow this machine is.
        let silence = try #require(sender.silence)
        #expect(silence <= asked.duration(to: .now))
        try await Task.sleep(for: .milliseconds(50))
        #expect(try #require(sender.silence) >= .milliseconds(50))
        for index in 0..<64 { sender.send(.file(FileChunk(transferID: 1, entry: UInt32(index), data: Data(count: 32 * 1024)))) }
        #expect(sender.unsentBytes > 32 * 1024)
        var chunks = 0
        for await event in receiver.events {
            if case .packet(.file) = event { chunks += 1 }
            if chunks == 64 { break }
        }
        for _ in 0..<2000 where sender.unsentBytes > 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(sender.unsentBytes == 0)
        // Too little to be confirmed yet. A third more than the text, as base64.
        sender.send(.message(.clipboard(ClipboardContent(text: String(repeating: "a", count: 5_000)))))
        try await Task.sleep(for: .milliseconds(200))
        #expect((6_600..<7_200).contains(sender.unsentBytes))
    }

    /// A newer version on the other side must not break the connection.
    @Test func skipsMessagesItDoesNotKnow() async throws {
        #expect(throws: DecodingError.self) { try Wire.decodeBody(Data(#"{"fromTheFuture":{}}"#.utf8), kind: .message) }
        let code = PairingCode.random()
        let (listener, port) = try await listen(code: code, reply: .clipboard(ClipboardContent(text: "after")), before: Data([0, 0, 0, 20, 0]) + Data(#"{"fromTheFuture":{}}"#.utf8) + Data([0, 0, 0, 2, 99, 1, 2]))
        defer { listener.cancel() }
        #expect(await firstMessage(port: port, code: code) == .clipboard(ClipboardContent(text: "after")))
    }

    @Test func wrongCodeIsRefused() async throws {
        let (listener, port) = try await listen(code: .random(), reply: .clipboard(ClipboardContent(text: "secret")))
        defer { listener.cancel() }
        #expect(await firstMessage(port: port, code: .random()) == nil)
    }

    @Test func pairingCodeParsing() throws {
        let code = PairingCode.random()
        #expect(PairingCode(code.formatted.lowercased() + " ") == code)
        #expect(PairingCode("1234") == nil)
    }
}
