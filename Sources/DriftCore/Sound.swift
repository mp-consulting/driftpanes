import AVFAudio

/// A moment of sound: one packet of AAC, in stereo from the agent and in mono from the client's microphone. Nothing is sent while the apps are silent.
public struct Sound: Sendable, Equatable {
    public static let channels = 2
    /// Every packet stands for this much sound.
    public static let frames = 1024
    /// What AAC takes here. Speakers with another rate are converted.
    public static let sampleRates: ClosedRange<UInt32> = 8_000...48_000

    public var sampleRate: UInt32
    /// The first one after silence. The client then knows that the pause before it is no gap.
    public var isStart: Bool
    public var packet: Data

    public init(sampleRate: UInt32, isStart: Bool = false, packet: Data) {
        self.sampleRate = sampleRate
        self.isStart = isStart
        self.packet = packet
    }

    static func format(sampleRate: UInt32, channels: Int) -> AVAudioFormat? {
        AVAudioFormat(settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Double(sampleRate), AVNumberOfChannelsKey: channels])
    }
}

/// Makes packets of what an app plays or a microphone hears.
///
/// Unchecked Sendable: only used from the queue the sound arrives on.
public final class SoundEncoder: @unchecked Sendable {
    /// Enough to push the last sound out of the encoder.
    private static let tail = 0.15

    private let channels: Int
    private let input: AVAudioFormat
    private let output: AVAudioFormat
    private let converter: AVAudioConverter
    /// Silence still to encode after the last sound.
    private var tailFrames = 0
    private var isStart = true

    public init?(sampleRate: Double, channels: Int = Sound.channels, bitRate: Int = 160_000) {
        let rate = min(sampleRate, Double(Sound.sampleRates.upperBound))
        guard let input = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: AVAudioChannelCount(channels), interleaved: true),
              let output = Sound.format(sampleRate: UInt32(rate), channels: channels), let converter = AVAudioConverter(from: input, to: output) else { return nil }
        // Low rates, such as a Bluetooth headset's during a call, offer less. An impossible one leaves no room for packets,
        // which AVFAudio answers with an exception.
        if let best = converter.applicableEncodeBitRates?.map(\.intValue).filter({ $0 <= bitRate }).max() { converter.bitRate = best }
        guard converter.maximumOutputPacketSize > 0 else { return nil }
        self.channels = channels
        self.input = input
        self.output = output
        self.converter = converter
    }

    /// From interleaved samples. `nil` for silence.
    public func encode(_ samples: UnsafeBufferPointer<Float>) -> [Sound]? {
        let frames = samples.count / channels
        guard frames > 0 else { return nil }
        if samples.contains(where: { $0 != 0 }) {
            tailFrames = Int(Self.tail * input.sampleRate)
        } else {
            guard tailFrames > 0 else {
                isStart = true
                return nil
            }
            tailFrames -= frames
        }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: AVAudioFrameCount(frames)), let target = buffer.floatChannelData?[0] else { return [] }
        buffer.frameLength = AVAudioFrameCount(frames)
        for index in 0..<frames * channels { target[index] = samples[index].isNaN ? 0 : max(-1, min(1, samples[index])) }
        return packets(from: buffer)
    }

    private func packets(from buffer: AVAudioPCMBuffer) -> [Sound] {
        var sounds: [Sound] = []
        let source = once(buffer)
        while true {
            let result = AVAudioCompressedBuffer(format: output, packetCapacity: 8, maximumPacketSize: converter.maximumOutputPacketSize)
            var error: NSError?
            let status = converter.convert(to: result, error: &error, withInputFrom: source)
            if let descriptions = result.packetDescriptions {
                for index in 0..<Int(result.packetCount) {
                    let packet = descriptions[index]
                    sounds.append(Sound(sampleRate: UInt32(output.sampleRate), isStart: isStart,
                                        packet: Data(bytes: result.data + Int(packet.mStartOffset), count: Int(packet.mDataByteSize))))
                    isStart = false
                }
            }
            guard status == .haveData, result.packetCount > 0 else { return sounds }
        }
    }
}

/// Gives a converter this buffer, and nothing after that.
private func once(_ buffer: AVAudioBuffer) -> AVAudioConverterInputBlock {
    nonisolated(unsafe) var rest: AVAudioBuffer? = buffer
    return { _, status in
        defer { rest = nil }
        status.pointee = rest == nil ? .noDataNow : .haveData
        return rest
    }
}

/// Turns packets back into sound.
public final class SoundDecoder {
    public let format: AVAudioFormat
    private let input: AVAudioFormat
    private let converter: AVAudioConverter

    public init?(sampleRate: UInt32, channels: Int = Sound.channels) {
        guard let input = Sound.format(sampleRate: sampleRate, channels: channels),
              let format = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: AVAudioChannelCount(channels)),
              let converter = AVAudioConverter(from: input, to: format) else { return nil }
        self.input = input
        self.format = format
        self.converter = converter
    }

    /// `nil` when there is nothing to play yet, or the packet is no good.
    public func decode(_ sound: Sound) -> AVAudioPCMBuffer? {
        guard !sound.packet.isEmpty, let result = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Sound.frames * 2)) else { return nil }
        let packet = AVAudioCompressedBuffer(format: input, packetCapacity: 1, maximumPacketSize: sound.packet.count)
        sound.packet.copyBytes(to: UnsafeMutableRawBufferPointer(start: packet.data, count: sound.packet.count))
        packet.byteLength = UInt32(sound.packet.count)
        packet.packetCount = 1
        packet.packetDescriptions?[0] = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(sound.packet.count))
        var error: NSError?
        let status = converter.convert(to: result, error: &error, withInputFrom: once(packet))
        if status == .error {
            converter.reset()
            return nil
        }
        return result.frameLength > 0 ? result : nil
    }
}

/// Keeps some sound in reserve, so an uneven network isn't heard. The reserve grows with every gap. What arrives late is
/// still played, a little faster until it's back in step with the picture: leaving it out would cost words.
public struct SoundPacing: Sendable {
    public enum Step: Equatable, Sendable { case play, playAfterPause(isGap: Bool), skip }

    /// How much faster it plays to catch up. Hardly noticeable, as the pitch stays.
    public static let catchUpRate: Float = 1.08
    private let reserves: ClosedRange<Double>
    /// Trailing further than this, it does leave out sound.
    private let limit: Double

    /// Silence before sound that starts, which becomes the reserve. In frames, like everything here.
    public private(set) var pause: Int
    public private(set) var isCatchingUp = false
    /// Nothing was waiting on purpose, so the next sound comes after no gap.
    private var isRestarted = true
    private let second: Double
    private var waiting = 0
    /// The least that was waiting lately. More than the reserve never got used, so it only delays.
    private var least = Int.max
    private var sinceCheck = 0
    private var calmSeconds = 0

    /// `isTalk` for someone speaking, who waits for an answer: that shouldn't trail by much.
    public init(sampleRate: UInt32, isTalk: Bool = false) {
        second = Double(sampleRate)
        reserves = 0.1...(isTalk ? 0.4 : 1.5)
        limit = isTalk ? 1 : 4
        pause = Int(second * reserves.lowerBound)
    }

    public mutating func arrived(frames: Int, isStart: Bool) -> Step {
        if waiting == 0 {
            let isGap = !isStart && !isRestarted
            if isGap {
                pause = min(pause * 2, Int(second * reserves.upperBound))
                calmSeconds = 0
            }
            waiting = pause + frames
            (least, sinceCheck, isCatchingUp, isRestarted) = (.max, 0, false, false)
            return .playAfterPause(isGap: isGap)
        }
        least = min(least, waiting)
        sinceCheck += frames
        if sinceCheck >= Int(second) {
            isCatchingUp = least > (isCatchingUp ? pause : pause + Int(second * 0.1))
            calmSeconds += 1
            // The network may have been better for a while.
            if calmSeconds == 60 {
                pause = max(pause * 3 / 4, Int(second * reserves.lowerBound))
                calmSeconds = 0
            }
            (least, sinceCheck) = (.max, 0)
        }
        guard waiting + frames <= Int(second * limit) else { return .skip }
        waiting += frames
        return .play
    }

    /// Nothing is waiting any more.
    public mutating func restart() { (waiting, isRestarted) = (0, true) }

    public mutating func played(frames: Int) { waiting = max(0, waiting - frames) }
}
