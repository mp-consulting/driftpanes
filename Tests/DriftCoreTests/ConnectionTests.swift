import Foundation
import Network
import Testing
@testable import DriftCore

@Suite(.timeLimit(.minutes(1)))
struct ConnectionTests {
    /// Runs a loopback agent that sends `reply` once the handshake succeeds.
    private func listen(code: PairingCode, reply: SharedMessage, before raw: Data = Data()) async throws -> (NWListener, NWEndpoint.Port) {
        let listener = try NWListener(using: PeerKey.accepting([code.key]), on: .any)
        return (listener, try await answer(on: listener, reply: reply, before: raw))
    }

    private func answer(on listener: NWListener, reply: SharedMessage = .clipboard(ClipboardContent(text: "hi")), before raw: Data = Data()) async throws -> NWEndpoint.Port {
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
        return try #require(listener.port)
    }

    private func firstMessage(port: NWEndpoint.Port, code: PairingCode) async -> SharedMessage? {
        await message(port: port, parameters: code.key.connecting())
    }

    private func message(port: NWEndpoint.Port, parameters: NWParameters) async -> SharedMessage? {
        let peer = PeerConnection(NWConnection(host: "127.0.0.1", port: port, using: parameters))
        peer.start()
        defer { peer.close() }
        for await event in peer.events {
            if case .packet(.message(.shared(let message))) = event { return message }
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
        let listener = try NWListener(using: PeerKey.accepting([code.key]), on: .any)
        let (accepted, continuation) = AsyncStream<PeerConnection>.makeStream()
        listener.newConnectionHandler = { continuation.yield(PeerConnection($0)) }
        let (states, state) = AsyncStream<NWListener.State>.makeStream()
        listener.stateUpdateHandler = { state.yield($0) }
        listener.start(queue: .global())
        defer { listener.cancel() }
        for await state in states { if case .ready = state { break } }
        let sender = PeerConnection(NWConnection(host: "127.0.0.1", port: try #require(listener.port), using: code.key.connecting()))
        sender.start()
        defer { sender.close() }
        var peers = accepted.makeAsyncIterator()
        let receiver = try #require(await peers.next())
        receiver.start()
        for await event in sender.events { if case .ready = event { break } }
        // Answered without anyone here reading the messages.
        #expect(sender.silence == nil)
        let asked = ContinuousClock.now
        sender.ping()
        for _ in 0..<2000 where sender.silence == nil { try await Task.sleep(for: .milliseconds(10)) }
        // Counted from the answer, however slow this machine is.
        let silence = try #require(sender.silence)
        #expect(silence <= asked.duration(to: .now))
        try await Task.sleep(for: .milliseconds(50))
        #expect(try #require(sender.silence) >= .milliseconds(50))
        for index in 0..<64 { sender.send(.file(FileChunk(transferID: 1, entry: UInt32(index), data: Data(count: 32 * 1024)))) }
        #expect(sender.unsentBytes > 32 * 1024)
        var chunks: [FileChunk] = []
        for await event in receiver.events {
            if case .packet(.file(let chunk)) = event { chunks.append(chunk) }
            if chunks.count == 64 { break }
        }
        // They arrived, but aren't written yet.
        try await Task.sleep(for: .milliseconds(200))
        #expect(sender.unsentBytes >= 64 * 32 * 1024)
        chunks.forEach(receiver.handled)
        for _ in 0..<2000 where sender.unsentBytes > 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(sender.unsentBytes == 0)
        // Too little to be confirmed yet. A third more than the text, as base64.
        sender.send(.message(.shared(.clipboard(ClipboardContent(text: String(repeating: "a", count: 5_000))))))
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

    /// The code and every paired Mac's key work side by side, and no others.
    @Test func eachKeyOpensTheDoor() async throws {
        let code = PairingCode.random()
        let clients = [PairedClient(id: UUID(), name: "One"), PairedClient(id: UUID(), name: "Two")]
        let listener = try NWListener(using: PeerKey.accepting([code.key] + clients.map(\.key)), on: .any)
        let port = try await answer(on: listener)
        defer { listener.cancel() }
        for key in [code.key] + clients.map(\.key) { #expect(await message(port: port, parameters: key.connecting()) != nil) }
        #expect(await message(port: port, parameters: PairedClient(id: clients[0].id, name: "").key.connecting()) == nil)
        #expect(await message(port: port, parameters: PairedClient(id: UUID(), name: "").key.connecting()) == nil)
    }

    @Test func everyConnectionHasFreshKeys() async throws {
        let code = PairingCode.random()
        let listener = try NWListener(using: PeerKey.accepting([code.key]), on: .any)
        let port = try await answer(on: listener)
        defer { listener.cancel() }
        let connection = NWConnection(host: "127.0.0.1", port: port, using: code.key.connecting())
        let (states, state) = AsyncStream<NWConnection.State>.makeStream()
        connection.stateUpdateHandler = { state.yield($0) }
        connection.start(queue: .global())
        defer { connection.cancel() }
        for await state in states { if case .ready = state { break } }
        let tls = try #require(connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata)
        #expect(sec_protocol_metadata_get_negotiated_tls_ciphersuite(tls.securityProtocolMetadata).rawValue == PeerKey.fresh)
    }

    /// Or an old agent could never be updated.
    @Test func reachesAnAgentWithoutFreshKeys() async throws {
        let code = PairingCode.random()
        let listener = try NWListener(using: PeerKey.parameters([code.key], suites: [PeerKey.old]), on: .any)
        let port = try await answer(on: listener)
        defer { listener.cancel() }
        #expect(await message(port: port, parameters: code.key.connecting()) != nil)
    }

    @Test func namesOfPairedMacsAreHarmless() {
        #expect(PairedClient(id: UUID(), name: "Studio\n\u{202E}Mac").name == "StudioMac")
        #expect(PairedClient(id: UUID(), name: String(repeating: "a", count: 500)).name.count == 60)
        #expect(PairedClient(id: UUID(), name: " \u{0}").name == " ")
        #expect(PairedClient(id: UUID(), name: "").name == "Mac")
    }

    @Test func pairingCodeParsing() throws {
        let code = PairingCode.random()
        #expect(PairingCode(code.formatted.lowercased() + " ") == code)
        #expect(PairingCode("1234") == nil)
    }
}

struct LocalNetworkTests {
    @Test func tellsARefusalByMacOSFromAMacThatIsNotThere() {
        #expect(LocalNetwork.isDenied(.posix(.EHOSTUNREACH), reason: .localNetworkDenied))
        // A name on the network isn't looked up at all, and the path may not say why yet.
        #expect(LocalNetwork.isDenied(.dns(-65570), reason: nil))
        #expect(!LocalNetwork.isDenied(.posix(.ECONNREFUSED), reason: nil))
        #expect(!LocalNetwork.isDenied(.posix(.EHOSTUNREACH), reason: .notAvailable))
        #expect(!LocalNetwork.isDenied(.dns(-65554), reason: nil))
    }
}
