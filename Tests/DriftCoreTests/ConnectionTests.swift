import Foundation
import Network
import Testing
@testable import DriftCore

@Suite(.timeLimit(.minutes(1)))
struct ConnectionTests {
    /// Runs a loopback agent that sends `reply` once the handshake succeeds.
    private func listen(code: PairingCode, reply: Message) async throws -> (NWListener, NWEndpoint.Port) {
        let listener = try NWListener(using: code.networkParameters(), on: .any)
        listener.newConnectionHandler = { raw in
            let peer = PeerConnection(raw)
            peer.start()
            Task { for await event in peer.events { if case .ready = event { peer.send(reply) } } }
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
