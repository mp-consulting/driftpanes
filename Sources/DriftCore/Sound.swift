import Foundation

/// A moment of sound: plain 16-bit stereo samples, interleaved and little-endian. Nothing is sent while the apps are silent.
public struct Sound: Sendable, Equatable {
    public static let channels = 2
    public static let bytesPerFrame = channels * MemoryLayout<Int16>.size
    /// What speakers really use. Anything else is a mistake.
    public static let sampleRates: ClosedRange<UInt32> = 8_000...384_000

    public var sampleRate: UInt32
    public var samples: Data

    public init(sampleRate: UInt32, samples: Data) {
        self.sampleRate = sampleRate
        self.samples = samples
    }

    public var frames: Int { samples.count / Self.bytesPerFrame }

    /// From interleaved stereo. `nil` for silence.
    public static func packed(_ samples: UnsafeBufferPointer<Float>) -> Data? {
        guard samples.contains(where: { $0 != 0 }) else { return nil }
        let integers = samples.prefix(samples.count / channels * channels).map {
            Int16(max(-1, min(1, $0.isNaN ? 0 : $0)) * Float(Int16.max)).littleEndian
        }
        return integers.withUnsafeBytes { Data($0) }
    }

    /// Fills one buffer per channel, each with room for `frames` samples.
    public func unpack(into channels: UnsafePointer<UnsafeMutablePointer<Float>>) {
        samples.withUnsafeBytes { bytes in
            for frame in 0..<frames {
                for channel in 0..<Self.channels {
                    let offset = frame * Self.bytesPerFrame + channel * MemoryLayout<Int16>.size
                    channels[channel][frame] = Float(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: Int16.self))) / Float(Int16.max)
                }
            }
        }
    }
}

/// Keeps a little sound in reserve, so an uneven network isn't heard, and never so much that it trails the picture.
public struct SoundPacing: Sendable {
    public enum Step: Equatable, Sendable { case play, playAfterPause, skip }

    /// Silence before the first sound, which becomes the reserve. In frames, like everything here.
    public let pause: Int
    private let limit: Int
    private let second: Int
    private var waiting = 0
    /// The least that was waiting lately. More than the reserve never got used, so it only delays.
    private var least = Int.max
    private var sinceCheck = 0
    private var surplus = 0

    public init(sampleRate: UInt32) {
        pause = Int(Double(sampleRate) * 0.06)
        limit = Int(Double(sampleRate) * 0.25)
        second = Int(sampleRate)
    }

    public mutating func arrived(frames: Int) -> Step {
        if waiting == 0 {
            waiting = pause + frames
            (least, sinceCheck, surplus) = (.max, 0, 0)
            return .playAfterPause
        }
        least = min(least, waiting)
        sinceCheck += frames
        if sinceCheck >= second {
            // Late sound came all at once after a gap: catch up in one go rather than trail from then on.
            surplus = least > pause * 2 ? least - pause : 0
            (least, sinceCheck) = (.max, 0)
        }
        if surplus >= frames {
            surplus -= frames
            return .skip
        }
        guard waiting + frames <= limit else { return .skip }
        waiting += frames
        return .play
    }

    public mutating func played(frames: Int) { waiting = max(0, waiting - frames) }
}
