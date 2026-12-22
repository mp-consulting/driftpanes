import AVFAudio
import DriftCore
import os

/// Plays what the remote apps play. Nothing starts before there is something to hear.
final class SoundPlayer {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    /// Plays faster without a higher pitch, to catch up after a gap.
    private let speed = AVAudioUnitTimePitch()
    private let log = Logger(subsystem: "com.mpconsulting.Driftpane", category: "sound")
    private var decoder: SoundDecoder?
    private var pacing = SoundPacing(sampleRate: 48_000)
    /// Tells late reports from before a restart apart.
    private var run = 0

    init() {
        engine.attach(node)
        engine.attach(speed)
    }

    func play(_ sound: Sound) {
        // It also stops by itself when the speakers or headphones change.
        if !engine.isRunning || decoder?.format.sampleRate != Double(sound.sampleRate) {
            stop()
            guard start(sampleRate: sound.sampleRate) else { return }
        }
        guard let buffer = decoder?.decode(sound) else { return }
        let frames = Int(buffer.frameLength)
        switch pacing.arrived(frames: frames, isStart: sound.isStart) {
        case .skip: return
        case .playAfterPause(let isGap):
            if isGap { log.notice("Sound arrived too late, now keeping \(self.pacing.pause) frames in reserve") }
            if let pause = silence(frames: pacing.pause, format: buffer.format) { schedule(pause) }
        case .play: break
        }
        let rate = pacing.isCatchingUp ? SoundPacing.catchUpRate : 1
        if speed.rate != rate { speed.rate = rate }
        schedule(buffer)
    }

    func stop() {
        run += 1
        node.stop()
        engine.stop()
    }

    private func start(sampleRate: UInt32) -> Bool {
        guard let decoder = SoundDecoder(sampleRate: sampleRate) else { return false }
        // What the network needed before still holds.
        if self.decoder?.format == decoder.format { pacing.restart() } else { pacing = SoundPacing(sampleRate: sampleRate) }
        self.decoder = decoder
        engine.connect(node, to: speed, format: decoder.format)
        engine.connect(speed, to: engine.mainMixerNode, format: decoder.format)
        do { try engine.start() } catch {
            log.error("Starting sound failed: \(error)")
            return false
        }
        node.play()
        return true
    }

    private func silence(frames: Int, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)), let channels = buffer.floatChannelData else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)
        for channel in 0..<Sound.channels { channels[channel].update(repeating: 0, count: frames) }
        return buffer
    }

    private func schedule(_ buffer: AVAudioPCMBuffer) {
        let frames = Int(buffer.frameLength)
        node.scheduleBuffer(buffer, completionCallbackType: .dataRendered) { [weak self, run] _ in
            Task { @MainActor in if let self, run == self.run { self.pacing.played(frames: frames) } }
        }
    }
}
