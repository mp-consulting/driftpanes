import AVFAudio
import CoreAudio
import os

/// Plays what the other Mac sends: on the client what its apps play, on the agent the client's microphone. Nothing starts before there
/// is something to hear.
@MainActor
public final class SoundPlayer {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    /// Plays faster without a higher pitch, to catch up after a gap.
    private let speed = AVAudioUnitTimePitch()
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.mpconsulting.Driftpane", category: "sound")
    private var decoder: SoundDecoder?
    private var pacing = SoundPacing(sampleRate: 48_000)
    /// Plays someone's microphone into this device, and never anywhere else. `nil` for the speakers.
    private let microphone: AudioDeviceID?
    /// Tells late reports from before a restart apart.
    private var run = 0

    public init(microphone: AudioDeviceID? = nil) {
        self.microphone = microphone
        engine.attach(node)
        engine.attach(speed)
    }

    /// False if it can't play at all.
    @discardableResult
    public func play(_ sound: Sound) -> Bool {
        // It also stops by itself when the speakers or headphones change.
        if !engine.isRunning || !isAimed || decoder?.format.sampleRate != Double(sound.sampleRate) {
            stop()
            guard start(sampleRate: sound.sampleRate) else { return false }
        }
        guard let buffer = decoder?.decode(sound) else { return true }
        let frames = Int(buffer.frameLength)
        switch pacing.arrived(frames: frames, isStart: sound.isStart) {
        case .skip: return true
        case .playAfterPause(let isGap):
            if isGap { log.notice("Sound arrived too late, now keeping \(self.pacing.pause) frames in reserve") }
            if let pause = silence(frames: pacing.pause, format: buffer.format) { schedule(pause) }
        case .play: break
        }
        let rate = pacing.isCatchingUp ? SoundPacing.catchUpRate : 1
        if speed.rate != rate { speed.rate = rate }
        schedule(buffer)
        return true
    }

    public func stop() {
        run += 1
        node.stop()
        engine.stop()
    }

    private func start(sampleRate: UInt32) -> Bool {
        guard let decoder = SoundDecoder(sampleRate: sampleRate, channels: microphone == nil ? Sound.channels : 1) else { return false }
        // What the network needed before still holds.
        if self.decoder?.format == decoder.format { pacing.restart() } else { pacing = SoundPacing(sampleRate: sampleRate, isTalk: microphone != nil) }
        self.decoder = decoder
        guard aim() else {
            log.error("The device for the microphone can't be used")
            return false
        }
        engine.connect(node, to: speed, format: decoder.format)
        engine.connect(speed, to: engine.mainMixerNode, format: decoder.format)
        do { try engine.start() } catch {
            log.error("Starting sound failed: \(error)")
            return false
        }
        guard isAimed else {
            engine.stop()
            return false
        }
        node.play()
        return true
    }

    /// The device the engine plays into.
    private var device: AudioDeviceID? {
        var device = AudioDeviceID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard let unit = engine.outputNode.audioUnit,
              AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, &size) == noErr else { return nil }
        return device
    }

    /// Nobody at that Mac should hear the microphone, so it's checked rather than trusted.
    private var isAimed: Bool { microphone == nil || device == microphone }

    /// The engine has to stand still.
    private func aim() -> Bool {
        guard var microphone else { return true }
        if !isAimed {
            guard let unit = engine.outputNode.audioUnit,
                  AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &microphone, UInt32(MemoryLayout<AudioDeviceID>.size)) == noErr,
                  isAimed else { return false }
        }
        // The first two channels, however many it has: that's where apps listen.
        let hardware = engine.outputNode.outputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: hardware.sampleRate, channels: min(hardware.channelCount, 2)) else { return false }
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: format)
        return true
    }

    private func silence(frames: Int, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)), let channels = buffer.floatChannelData else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)
        for channel in 0..<Int(format.channelCount) { channels[channel].update(repeating: 0, count: frames) }
        return buffer
    }

    private func schedule(_ buffer: AVAudioPCMBuffer) {
        let frames = Int(buffer.frameLength)
        node.scheduleBuffer(buffer, completionCallbackType: .dataRendered) { [weak self, run] _ in
            Task { @MainActor in if let self, run == self.run { self.pacing.played(frames: frames) } }
        }
    }
}
