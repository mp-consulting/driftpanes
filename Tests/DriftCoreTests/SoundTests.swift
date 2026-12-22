import AVFAudio
import DriftCore
import Foundation
import Testing

@Suite struct SoundTests {
    /// A second of a tone, in pieces as Core Audio delivers them.
    private func tone(rate: Double, seconds: Double = 1) -> [[Float]] {
        let frames = Int(rate * seconds)
        let samples = (0..<frames).flatMap { frame -> [Float] in
            let value = Float(sin(Double(frame) / rate * 440 * 2 * .pi)) * 0.5
            return [value, value]
        }
        return stride(from: 0, to: samples.count, by: 1024).map { Array(samples[$0..<min($0 + 1024, samples.count)]) }
    }

    @Test(arguments: [16_000.0, 24_000, 44_100, 48_000, 96_000]) func survivesTheTrip(rate: Double) throws {
        let encoder = try #require(SoundEncoder(sampleRate: rate))
        var decoder: SoundDecoder?, bytes = 0, starts = 0, heard: [Float] = []
        for piece in tone(rate: rate) + Array(repeating: [Float](repeating: 0, count: 1024), count: 40) {
            for sound in piece.withUnsafeBufferPointer({ encoder.encode($0) }) ?? [] {
                let data = try Wire.encode(.sound(sound))
                bytes += data.count
                guard case .sound(let arrived) = try Wire.decodeBody(data.dropFirst(Wire.headerSize), kind: .sound) else { return }
                #expect(arrived == sound)
                if arrived.isStart { starts += 1 }
                if decoder == nil { decoder = SoundDecoder(sampleRate: arrived.sampleRate) }
                if let buffer = decoder?.decode(arrived), let channel = buffer.floatChannelData?[0] { heard += UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)) }
            }
        }
        #expect(starts == 1)
        // A tenth of the 176 KB it would be without compression, or little more.
        #expect(bytes < 30_000)
        let outputRate = min(rate, 48_000)
        let loud = heard.count { abs($0) > 0.02 }
        #expect(Double(loud) > outputRate * 0.93 && Double(loud) < outputRate * 1.05)
        // The same tone: 440 times up and down.
        let crossings = zip(heard, heard.dropFirst()).count { $0 < 0 && $1 >= 0 && $1 - $0 > 0.005 }
        #expect((430...450).contains(crossings))
    }

    @Test func limitsWhatIsTooLoudOrNoNumber() throws {
        let encoder = try #require(SoundEncoder(sampleRate: 48_000))
        let decoder = try #require(SoundDecoder(sampleRate: 48_000))
        for _ in 0..<20 {
            for sound in [Float]([5, -9, .nan, .infinity]).withUnsafeBufferPointer({ encoder.encode($0) }) ?? [] {
                guard let buffer = decoder.decode(sound), let channel = buffer.floatChannelData?[0] else { continue }
                #expect(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)).allSatisfy { abs($0) < 2 })
            }
        }
    }

    @Test func sendsNothingForSilence() throws {
        let encoder = try #require(SoundEncoder(sampleRate: 48_000))
        #expect([Float](repeating: 0, count: 1024).withUnsafeBufferPointer { encoder.encode($0) } == nil)
    }

    @Test func survivesADamagedPacket() throws {
        let decoder = try #require(SoundDecoder(sampleRate: 48_000))
        _ = decoder.decode(Sound(sampleRate: 48_000, packet: Data((0..<200).map { UInt8($0) })))
        _ = decoder.decode(Sound(sampleRate: 48_000, packet: Data()))
    }

    @Test(arguments: [Data([0, 0, 0xBB, 0x80]), Data([0, 0, 0xBB, 0x80, 1]), Data([0, 0, 0, 0, 1, 2, 3, 4])])
    func refusesNothingOrNoRate(body: Data) {
        #expect(throws: Wire.WireError.malformedSound) { try Wire.decodeBody(body, kind: .sound) }
    }

    /// Plays 48 kHz sound that is sent steadily and arrives with these delays. Returns the gaps in the last half.
    private func gaps(seconds: Int, delay: (Int) -> Int) -> (all: Int, late: Int, skipped: Int, trailing: Int) {
        var pacing = SoundPacing(sampleRate: 48_000)
        let count = seconds * 47, frames = Sound.frames
        // Time in frames. The network keeps the order.
        var arrivals: [Int] = []
        for index in 0..<count { arrivals.append(max(arrivals.last ?? 0, index * frames + delay(index))) }
        var next = 0, queued = 0, unplayed = 0.0, all = 0, late = 0, skipped = 0
        for time in stride(from: 0, to: count * frames, by: 256) {
            while next < count, arrivals[next] <= time {
                switch pacing.arrived(frames: frames, isStart: next == 0) {
                case .playAfterPause:
                    if next > 0 { all += 1; if next > count / 2 { late += 1 } }
                    queued += pacing.pause + frames
                case .play: queued += frames
                case .skip: skipped += 1
                }
                next += 1
            }
            unplayed += 256 * Double(pacing.isCatchingUp ? SoundPacing.catchUpRate : 1)
            let played = min(queued, Int(unplayed))
            unplayed -= unplayed.rounded(.down)
            queued -= played
            pacing.played(frames: played)
        }
        return (all, late, skipped, queued)
    }

    @Test func steadyNetworkHasNoGaps() {
        let result = gaps(seconds: 30) { _ in 2_000 }
        #expect(result.all == 0 && result.skipped == 0 && result.trailing < 9_600)
    }

    @Test func gapsStopOnAnUnevenNetwork() {
        // Up to 0.4 s late, every other second.
        let result = gaps(seconds: 60) { (40..<45).contains($0 % 94) ? 19_200 : 1_000 }
        #expect(result.all >= 1 && result.all <= 4 && result.late == 0 && result.skipped == 0)
    }

    @Test func catchesUpAfterALongGapWithoutLosingAnything() {
        let result = gaps(seconds: 60) { (400..<405).contains($0) ? 72_000 : 1_000 }
        #expect(result.all == 1 && result.skipped == 0)
        #expect(result.trailing < 24_000)
    }

    /// Other headphones, or sound switched off for a while.
    @Test func aRestartIsNoGap() {
        var pacing = SoundPacing(sampleRate: 48_000)
        let first = pacing.pause
        for _ in 0..<3 {
            #expect(pacing.arrived(frames: Sound.frames, isStart: false) == .playAfterPause(isGap: false))
            pacing.restart()
        }
        #expect(pacing.pause == first)
        _ = pacing.arrived(frames: Sound.frames, isStart: false)
        pacing.played(frames: .max / 2)
        _ = pacing.arrived(frames: Sound.frames, isStart: false)
        #expect(pacing.pause == first * 2)
    }

    @Test func neverTrailsForLong() {
        var pacing = SoundPacing(sampleRate: 48_000)
        let steps = (0..<200).map { pacing.arrived(frames: Sound.frames, isStart: $0 == 0) }
        #expect(steps.last == .skip)
    }
}
