import CryptoKit
import Foundation
import Network
import Testing
@testable import DriftCore

struct VideoOrderTests {
    private func frame(_ number: UInt32, isKey: Bool = false) -> VideoFrame {
        VideoFrame(windowID: 1, isKeyframe: isKey, content: nil, data: Data([1]), number: number)
    }

    @Test func letsThroughOnlyWhatCanBeDecoded() {
        var order = VideoOrder()
        #expect(order.arrived(frame(1, isKey: true), at: 0) == .show)
        #expect(order.arrived(frame(2), at: 0) == .show)
        // 3 is missing.
        #expect(order.arrived(frame(4), at: 0) == .skipAndAsk)
        #expect(order.arrived(frame(5), at: 0.1) == .skip)
        #expect(order.arrived(frame(6), at: 0.7) == .skipAndAsk)
        #expect(order.arrived(frame(7, isKey: true), at: 0.8) == .show)
        // The slower way.
        #expect(order.arrived(frame(3, isKey: true), at: 0.9) == .skip)
        #expect(order.arrived(frame(8), at: 0.9) == .show)
    }
}

struct DirectSealTests {
    private func pair() throws -> (DirectSeal, DirectSeal) {
        let keys = [Curve25519.KeyAgreement.PrivateKey(), .init()]
        let seals = try [false, true].enumerated().map { index, isAnswer in
            try DirectSeal(own: keys[index], other: keys[1 - index].publicKey.rawRepresentation,
                           offer: DirectOffer(id: 1, isAnswer: isAnswer, key: keys[index].publicKey.rawRepresentation, addresses: [], usesInternet: false))
        }
        return (seals[0], seals[1])
    }

    @Test func opensOnlyTheOtherSidesPacketsAndOnlyOnce() throws {
        var (client, agent) = try pair(), (stranger, _) = try pair()
        let packets = try (0..<3000).map { try client.seal(Data([UInt8($0 & 0xFF)])) }
        #expect(agent.open(packets[1]) == Data([1]))
        #expect(agent.open(packets[0]) == Data([0]))
        #expect(agent.open(packets[1]) == nil)
        #expect(agent.open(try stranger.seal(Data([1]))) == nil)
        // Its own packet, sent back.
        #expect(client.open(packets[2]) == nil)
        var changed = packets[2]
        changed[10] ^= 1
        #expect(agent.open(changed) == nil)
        #expect(agent.open(packets[2]) == Data([2]))
        #expect(agent.open(packets[2999]) != nil)
        // Too old to tell whether it was here before.
        #expect(agent.open(packets[3]) == nil)
        #expect(agent.open(packets[2500]) != nil)
        #expect(agent.open(packets[2500]) == nil)
        #expect(agent.open(Data()) == nil)
    }
}

@Suite(.serialized, .timeLimit(.minutes(1))) struct DirectLinkTests {
    /// 192.0.2.1:32853, from RFC 5769.
    @Test func readsAnAddressFromAServer() {
        let header = Data([1, 1, 0, 12, 0x21, 0x12, 0xA4, 0x42]) + Data(count: 12)
        #expect(DirectLink.publicAddress(in: header + Data([0, 0x20, 0, 8, 0, 1, 0xA1, 0x47, 0xE1, 0x12, 0xA6, 0x43])) == DirectAddress(host: "192.0.2.1", port: 32853))
        #expect(DirectLink.publicAddress(in: header + Data([0, 0x20, 0xFF, 8, 0])) == nil)
    }

    private func connect(answers: Bool) async throws -> (agent: PeerConnection, client: PeerConnection, listener: NWListener) {
        let code = PairingCode.random()
        let listener = try NWListener(using: PeerKey.accepting([code.key]), on: .any)
        let (accepted, continuation) = AsyncStream<PeerConnection>.makeStream()
        listener.newConnectionHandler = { continuation.yield(PeerConnection($0, answersDirectOffers: answers)) }
        let (states, state) = AsyncStream<NWListener.State>.makeStream()
        listener.stateUpdateHandler = { state.yield($0) }
        listener.start(queue: .global())
        for await state in states { if case .ready = state { break } }
        let client = PeerConnection(NWConnection(host: "127.0.0.1", port: try #require(listener.port), using: code.key.connecting()))
        client.start()
        var peers = accepted.makeAsyncIterator()
        let agent = try #require(await peers.next())
        agent.start()
        for await event in client.events { if case .ready = event { break } }
        return (agent, client, listener)
    }

    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<2000 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(condition())
    }

    @Test func videoAndSoundGoDirectly() async throws {
        let (agent, client, listener) = try await connect(answers: true)
        defer { agent.close(); client.close(); listener.cancel() }
        let format = Packet.message(.agent(.videoFormat(windowID: 7, parameterSets: [Data([9])], pixelsPerPoint: 2)))
        let way = agent.mediaWay
        agent.sendMedia([format, .video(VideoFrame(windowID: 7, isKeyframe: true, data: Data([0])))])
        client.lookForDirectWay(usesInternet: false)
        try await eventually { agent.isDirect && client.isDirect }
        #expect(agent.mediaWay != way)
        // Nothing on the main connection counts it any more.
        let before = agent.unsentBytes
        for number in 1...60 {
            let data = Data((0..<20_000).map { UInt8(truncatingIfNeeded: $0 &+ number) })
            agent.sendMedia((number == 1 ? [format] : []) + [.video(VideoFrame(windowID: 7, isKeyframe: number == 1, data: data))])
            agent.send(.sound(Sound(sampleRate: 48_000, packet: Data([UInt8(number)]))))
            #expect(agent.takesSound)
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(agent.unsentBytes <= before + 2000)
        var frames: [UInt8] = [], sounds: [UInt8] = [], formats = 0
        for await event in client.events {
            switch event {
            case .packet(.video(let frame)): frames.append(frame.data[0])
            case .packet(.sound(let sound)): sounds.append(sound.packet[0])
            case .packet(.message(.agent(.videoFormat))): formats += 1
            default: break
            }
            if frames.count == 61, sounds.count == 60 { break }
        }
        #expect(frames == Array(0...60))
        #expect(sounds == Array(1...60))
        #expect(formats == 2)
    }

    @Test func theMicrophoneGoesDirectlyToo() async throws {
        let (agent, client, listener) = try await connect(answers: true)
        defer { agent.close(); client.close(); listener.cancel() }
        client.lookForDirectWay(usesInternet: false)
        try await eventually { agent.isDirect && client.isDirect }
        let before = client.unsentBytes
        for number in 1...30 {
            #expect(client.takesMicrophone)
            client.send(.sound(Sound(sampleRate: 48_000, packet: Data([UInt8(number)]))))
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(client.unsentBytes <= before + 1000)
        var sounds: [UInt8] = []
        for await event in agent.events {
            if case .packet(.sound(let sound)) = event { sounds.append(sound.packet[0]) }
            if sounds.count == 30 { break }
        }
        #expect(sounds == Array(1...30))
    }

    /// An older agent, or one whose network doesn't allow it.
    @Test func staysOnTheMainConnectionWithoutAnAnswer() async throws {
        let (agent, client, listener) = try await connect(answers: false)
        defer { agent.close(); client.close(); listener.cancel() }
        client.lookForDirectWay(usesInternet: false)
        try await Task.sleep(for: .milliseconds(500))
        #expect(!agent.isDirect && !client.isDirect)
        agent.send(.video(VideoFrame(windowID: 7, isKeyframe: true, data: Data([5]))))
        for await event in client.events {
            guard case .packet(.video(let frame)) = event else { continue }
            #expect(frame.data == Data([5]))
            break
        }
    }

    @Test func goesBackWhenTheDirectWayIsGone() async throws {
        let (agent, client, listener) = try await connect(answers: true)
        defer { agent.close(); client.close(); listener.cancel() }
        client.lookForDirectWay(usesInternet: false)
        try await eventually { agent.isDirect && client.isDirect }
        // Only the client's end of it. The agent has to notice by itself.
        client.dropDirectWay()
        try await eventually { !agent.isDirect }
        agent.send(.video(VideoFrame(windowID: 7, isKeyframe: true, data: Data([5]))))
        for await event in client.events {
            guard case .packet(.video(let frame)) = event else { continue }
            #expect(frame.data == Data([5]))
            break
        }
    }
}
