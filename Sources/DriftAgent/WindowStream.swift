import CoreMedia
import DriftCore
import ScreenCaptureKit

/// Captures one window, encodes it and sends it.
///
/// Unchecked Sendable: all mutable state is only touched on `queue`.
nonisolated final class WindowStream: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    /// Above this much unsent data the link is behind, so new frames wait.
    private static let backlogLimit = 512 * 1024

    let windowID: CGWindowID
    private let peer: PeerConnection
    private let onStop: @Sendable (String) -> Void
    private let queue: DispatchQueue
    private let filter: SCContentFilter

    private var stream: SCStream?
    private var encoder: HEVCEncoder?
    private var latest: CVPixelBuffer?
    private var isLatestSent = true
    private var isRetryScheduled = false
    private var needsKeyframe = true

    init(window: SCWindow, peer: PeerConnection, onStop: @escaping @Sendable (String) -> Void) {
        windowID = window.windowID
        self.peer = peer
        self.onStop = onStop
        filter = SCContentFilter(desktopIndependentWindow: window)
        queue = DispatchQueue(label: "driftpane.window.\(window.windowID)", qos: .userInteractive)
    }

    func start(size: CGSize) async throws {
        let stream = SCStream(filter: filter, configuration: configuration(for: size), delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        queue.sync { self.stream = stream }
        try await stream.startCapture()
    }

    func resize(to size: CGSize) async throws {
        try await queue.sync { stream }?.updateConfiguration(configuration(for: size))
    }

    func stop() {
        let stream = queue.sync {
            defer { self.stream = nil; encoder = nil; latest = nil }
            return self.stream
        }
        stream?.stopCapture { _ in }
    }

    func requestKeyframe() {
        queue.async { [self] in
            needsKeyframe = true
            isLatestSent = false
            sendLatest()
        }
    }

    private func configuration(for size: CGSize) -> SCStreamConfiguration {
        let scale = CGFloat(filter.pointPixelScale)
        // 4:2:0 video needs even dimensions.
        func pixels(_ points: CGFloat) -> Int { max(2, Int((points * scale / 2).rounded()) * 2) }
        let configuration = SCStreamConfiguration()
        configuration.width = pixels(size.width)
        configuration.height = pixels(size.height)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        // Keep sending the whole window when it hangs off the edge of the remote screen.
        configuration.ignoreGlobalClipSingleWindow = true
        configuration.queueDepth = 5
        return configuration
    }

    /// The video has no transparency, so the client needs the corner radius to clip its window the same way.
    func cornerRadius(size: CGSize) async -> Double? {
        let configuration = configuration(for: size)
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.backgroundColor = .clear
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration),
              let row = image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: 1)) else { return nil }
        var pixels = [UInt8](repeating: 0, count: row.width * 4)
        let isDrawn = pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: row.width, height: 1, bitsPerComponent: 8,
                                          bytesPerRow: row.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(row, in: CGRect(x: 0, y: 0, width: row.width, height: 1))
            return true
        }
        guard isDrawn else { return nil }
        let alpha = stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
        return Double(WindowRules.cornerRadius(topRowAlpha: alpha)) / Double(filter.pointPixelScale)
    }

    // MARK: SCStream callbacks (output arrives on `queue`)

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]]
        guard let status = attachments?.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue,
              let buffer = sample.imageBuffer else { return }
        latest = buffer
        isLatestSent = false
        sendLatest()
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        onStop(error.localizedDescription)
    }

    /// Skips before encoding, never after: dropping an encoded frame would corrupt the ones that follow.
    /// The newest frame is kept and retried, because a window that stops moving sends no more frames.
    private func sendLatest() {
        guard let latest, !isLatestSent else { return }
        guard peer.unsentBytes < Self.backlogLimit else {
            guard !isRetryScheduled else { return }
            isRetryScheduled = true
            queue.asyncAfter(deadline: .now() + .milliseconds(15)) { [weak self] in
                self?.isRetryScheduled = false
                self?.sendLatest()
            }
            return
        }
        do {
            let width = CVPixelBufferGetWidth(latest), height = CVPixelBufferGetHeight(latest)
            if encoder?.width != width || encoder?.height != height {
                encoder?.finish()
                encoder = try HEVCEncoder(width: width, height: height) { [peer, windowID] parameterSets, data in
                    if let parameterSets {
                        peer.send(.videoFormat(windowID: windowID, parameterSets: parameterSets))
                    }
                    peer.send(.video(VideoFrame(windowID: windowID, isKeyframe: parameterSets != nil, data: data)))
                }
                needsKeyframe = true
            }
            // A resent frame needs a fresh timestamp: the encoder wants them increasing.
            let time = CMClockGetTime(CMClockGetHostTimeClock())
            try encoder?.encode(latest, at: time, forceKeyframe: needsKeyframe)
            needsKeyframe = false
            isLatestSent = true
        } catch {
            onStop("\(error)")
        }
    }
}
