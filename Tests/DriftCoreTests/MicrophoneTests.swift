import Foundation
import Testing
@testable import DriftCore

@Suite struct MicrophoneTests {
    private func device(_ id: UInt32, _ name: String, isVirtual: Bool = true, hasInput: Bool = true, hasOutput: Bool = true) -> AudioDevice {
        AudioDevice(id: id, name: name, isVirtual: isVirtual, hasInput: hasInput, hasOutput: hasOutput)
    }

    @Test func findsTheVirtualDevice() {
        let others = [device(1, "MacBook Pro Speakers", isVirtual: false, hasInput: false), device(2, "ZoomAudioDevice"), device(3, "Microsoft Teams Audio")]
        #expect(AudioDevice.loopback(in: others) == nil)
        #expect(AudioDevice.loopback(in: others + [device(4, "Soundflower (2ch)"), device(5, "BlackHole 16ch"), device(6, "BlackHole 2ch")])?.id == 6)
        #expect(AudioDevice.loopback(in: others + [device(4, "Soundflower (2ch)"), device(5, "BlackHole 64ch")])?.id == 5)
        #expect(AudioDevice.loopback(in: [device(4, "VB-Cable")])?.id == 4)
        // An aggregate of BlackHole and the speakers would be heard there.
        #expect(AudioDevice.loopback(in: [device(7, "BlackHole and Speakers", isVirtual: false)]) == nil)
        #expect(AudioDevice.loopback(in: [device(8, "BlackHole 2ch", hasOutput: false), device(9, "BlackHole 2ch", hasInput: false)]) == nil)
    }

    @Test func followsTheInputButNotAfterUnplugging() {
        #expect(MicrophoneChoice.next(used: "a", isConnected: true, standard: "a", before: "a") == .stay)
        #expect(MicrophoneChoice.next(used: "a", isConnected: true, standard: "b", before: "a") == .stay)
        #expect(MicrophoneChoice.next(used: "a", isConnected: true, standard: "b", before: "b") == .change)
        #expect(MicrophoneChoice.next(used: "a", isConnected: false, standard: "b", before: "b") == .stop)
        #expect(MicrophoneChoice.next(used: "a", isConnected: true, standard: nil, before: "a") == .stop)
    }

    @Test func aVoiceSurvivesInMono() throws {
        let encoder = try #require(SoundEncoder(sampleRate: 48_000, channels: 1, bitRate: 64_000))
        let decoder = try #require(SoundDecoder(sampleRate: 48_000, channels: 1))
        var heard: [Float] = [], bytes = 0
        for piece in 0..<100 {
            let samples = (0..<480).map { sin(Float(piece * 480 + $0) * 2 * .pi * 440 / 48_000) / 2 }
            for sound in samples.withUnsafeBufferPointer({ encoder.encode($0) }) ?? [] {
                bytes += sound.packet.count
                guard let buffer = decoder.decode(sound), let channel = buffer.floatChannelData?[0] else { continue }
                #expect(buffer.format.channelCount == 1)
                heard += UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))
            }
        }
        #expect(heard.count > 40_000 && bytes < 12_000)
        let middle = heard[10_000..<30_000], loudness = (middle.map { $0 * $0 }.reduce(0, +) / Float(middle.count)).squareRoot()
        #expect(abs(loudness - 0.354) < 0.03)
    }

    /// An answer that comes seconds later is no conversation.
    @Test func talkNeverTrailsByMuch() {
        var pacing = SoundPacing(sampleRate: 48_000, isTalk: true)
        for _ in 0..<10 {
            _ = pacing.arrived(frames: Sound.frames, isStart: false)
            pacing.played(frames: 1_000_000)
        }
        #expect(pacing.pause == 19_200)
        let steps = (0..<200).map { pacing.arrived(frames: Sound.frames, isStart: $0 == 0) }
        #expect(steps.count { $0 != .skip } * Sound.frames + pacing.pause <= 48_000)
    }

    @Test func messagesArrive() throws {
        for message: Message in [.client(.microphone(true)), .agent(.microphoneState(.playing(device: "BlackHole 2ch"))), .agent(.microphoneState(.noDevice))] {
            let body = try Wire.encode(.message(message)).dropFirst(Wire.headerSize)
            #expect(try Wire.decodeBody(Data(body), kind: .message) == .message(message))
        }
    }
}
