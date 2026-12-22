import AVFAudio
import DriftCore
import os

/// Plays what the remote apps play. Nothing starts before there is something to hear.
final class SoundPlayer {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let log = Logger(subsystem: "com.mpconsulting.Driftpane", category: "sound")
    private var format: AVAudioFormat?
    private var pacing = SoundPacing(sampleRate: 48_000)
    /// Tells late reports from before a restart apart.
    private var run = 0

    init() { engine.attach(node) }

    func play(_ sound: Sound) {
        // It also stops by itself when the speakers or headphones change.
        if !engine.isRunning || format?.sampleRate != Double(sound.sampleRate) {
            stop()
            guard start(sampleRate: sound.sampleRate) else { return }
        }
        switch pacing.arrived(frames: sound.frames) {
        case .skip: return
        case .playAfterPause:
            let pause = pacing.pause
            schedule(frames: pause) { channels in
                for channel in 0..<Sound.channels { channels[channel].update(repeating: 0, count: pause) }
            }
        case .play: break
        }
        schedule(frames: sound.frames, fill: sound.unpack)
    }

    func stop() {
        run += 1
        node.stop()
        engine.stop()
    }

    private func start(sampleRate: UInt32) -> Bool {
        format = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: AVAudioChannelCount(Sound.channels))
        pacing = SoundPacing(sampleRate: sampleRate)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        do { try engine.start() } catch {
            log.error("Starting sound failed: \(error)")
            return false
        }
        node.play()
        return true
    }

    private func schedule(frames: Int, fill: (UnsafePointer<UnsafeMutablePointer<Float>>) -> Void) {
        guard let format, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let channels = buffer.floatChannelData else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        fill(channels)
        node.scheduleBuffer(buffer, completionCallbackType: .dataRendered) { [weak self, run] _ in
            Task { @MainActor in if let self, run == self.run { self.pacing.played(frames: frames) } }
        }
    }
}
