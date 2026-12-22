import DriftCore
import Foundation
import Testing

@Suite struct SoundTests {
    private func trip(_ samples: [Float]) throws -> [[Float]] {
        let packed = try #require(samples.withUnsafeBufferPointer { Sound.packed($0) })
        let data = try Wire.encode(.sound(Sound(sampleRate: 44_100, samples: packed)))
        guard case .sound(let sound) = try Wire.decodeBody(data.dropFirst(Wire.headerSize), kind: .sound) else { return [] }
        #expect(sound.sampleRate == 44_100)
        let channels = (0..<Sound.channels).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: sound.frames) }
        defer { channels.forEach { $0.deallocate() } }
        sound.unpack(into: channels)
        return channels.map { Array(UnsafeBufferPointer(start: $0, count: sound.frames)) }
    }

    @Test func survivesTheTrip() throws {
        let result = try trip([0, 0.25, 0.5, -1, -0.5, 0])
        for (channel, original) in zip(result, [[0, 0.5, -0.5], [0.25, -1, 0]] as [[Float]]) {
            #expect(channel.count == original.count)
            for (a, b) in zip(channel, original) { #expect(abs(a - b) < 0.0001) }
        }
    }

    @Test func limitsWhatIsTooLoudOrNoNumber() throws {
        #expect(try trip([2, -3, .nan, 1]) == [[1, 0], [-1, 1]])
    }

    @Test func sendsNothingForSilence() {
        #expect([Float](repeating: 0, count: 8).withUnsafeBufferPointer { Sound.packed($0) } == nil)
    }

    @Test(arguments: [Data([0, 0, 0xBB, 0x80]), Data([0, 0, 0xBB, 0x80, 1, 2, 3]), Data([0, 0, 0, 0, 1, 2, 3, 4])])
    func refusesHalfASampleOrNoRate(body: Data) {
        #expect(throws: Wire.WireError.malformedSound) { try Wire.decodeBody(body, kind: .sound) }
    }

    @Test func pausesFirstAndAfterAGap() {
        var pacing = SoundPacing(sampleRate: 48_000)
        #expect(pacing.arrived(frames: 960) == .playAfterPause)
        #expect(pacing.arrived(frames: 960) == .play)
        pacing.played(frames: pacing.pause)
        pacing.played(frames: 1920)
        #expect(pacing.arrived(frames: 960) == .playAfterPause)
    }

    @Test func catchesUpAfterLateSoundCameAllAtOnce() {
        var pacing = SoundPacing(sampleRate: 48_000)
        for _ in 0..<18 { _ = pacing.arrived(frames: 480) }
        // From here on as much comes in as is played.
        var skipped = 0
        for _ in 0..<400 {
            if pacing.arrived(frames: 480) == .skip { skipped += 1 }
            pacing.played(frames: 480)
        }
        #expect(skipped >= 15 && skipped <= 20)
    }

    @Test func skipsRatherThanTrailThePicture() {
        var pacing = SoundPacing(sampleRate: 48_000)
        let steps = (0..<30).map { _ in pacing.arrived(frames: 960) }
        #expect(steps.last == .skip)
        pacing.played(frames: 4800)
        #expect(pacing.arrived(frames: 960) == .play)
    }
}
