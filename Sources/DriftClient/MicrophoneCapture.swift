import AVFoundation
import DriftCore

/// Records from the system's input, and follows when the user chooses another one. Never opened before the user turned it on.
final class MicrophoneCapture {
    /// Unchecked Sendable: the session is only changed on `queue`.
    private nonisolated final class Recorder: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
        let session = AVCaptureSession()
        /// Starting and stopping takes a while.
        private let queue = DispatchQueue(label: "driftpane.microphone.control")
        private let output = AVCaptureAudioDataOutput()
        private let take: MicrophoneSystem.Take

        init(take: @escaping MicrophoneSystem.Take) {
            self.take = take
            super.init()
            output.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Microphone.sampleRate, AVNumberOfChannelsKey: 1,
                                    AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
            output.setSampleBufferDelegate(self, queue: DispatchQueue(label: "driftpane.microphone", qos: .userInteractive))
            if session.canAddOutput(output) { session.addOutput(output) }
        }

        func use(_ input: AVCaptureDeviceInput) {
            nonisolated(unsafe) let input = input
            queue.async { [self] in
                session.beginConfiguration()
                session.inputs.forEach(session.removeInput)
                if session.canAddInput(input) { session.addInput(input) }
                session.commitConfiguration()
                if !session.isRunning { session.startRunning() }
            }
        }

        func stop() { queue.async { [self] in session.stopRunning() } }

        func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
            try? buffer.withAudioBufferList { list, _ in
                if let samples = list.first { take(UnsafeBufferPointer<Float>(samples)) }
            }
        }
    }

    private let recorder: Recorder
    private let onEnd: () -> Void
    private var device: AVCaptureDevice
    /// As of the last look.
    private var standard: String?
    /// Looks in a row without the session running. Starting takes some.
    private var idleLooks = 0
    private var watch: Task<Void, Never>?

    /// `nil` without a microphone.
    init?(take: @escaping MicrophoneSystem.Take, onEnd: @escaping () -> Void) {
        guard let device = AVCaptureDevice.default(for: .audio), let input = try? AVCaptureDeviceInput(device: device) else { return nil }
        self.device = device
        self.onEnd = onEnd
        recorder = Recorder(take: take)
        recorder.use(input)
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self else { return }
                follow()
            }
        }
    }

    func stop() {
        watch?.cancel()
        recorder.stop()
    }

    private func follow() {
        let new = AVCaptureDevice.default(for: .audio)
        defer { standard = new?.uniqueID }
        idleLooks = recorder.session.isRunning ? 0 : idleLooks + 1
        guard idleLooks < 10 else { return end() }
        switch MicrophoneChoice.next(used: device.uniqueID, isConnected: device.isConnected, standard: new?.uniqueID, before: standard) {
        case .stay: break
        case .stop: end()
        case .change:
            guard let new, let input = try? AVCaptureDeviceInput(device: new) else { return end() }
            device = new
            recorder.use(input)
        }
    }

    private func end() {
        stop()
        onEnd()
    }
}
