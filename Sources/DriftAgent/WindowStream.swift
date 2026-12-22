import AppKit
import CoreMedia
import DriftCore
import ScreenCaptureKit

/// Captures one window, encodes it and sends it.
///
/// Unchecked Sendable: all mutable state is only touched on `queue`.
nonisolated final class WindowStream: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    /// Above this much unsent data the link is behind, so new frames wait.
    private static let backlogLimit = 512 * 1024

    /// What to capture. Any capture that names a window makes macOS replace its red, yellow and green buttons with a sharing
    /// control. Capturing the display without the other apps doesn't, but needs the window to be entirely on it.
    ///
    /// Unchecked Sendable: ScreenCaptureKit's descriptions of displays and apps never change.
    struct Aim: @unchecked Sendable {
        /// The window, or more to leave it room. Global points.
        var area: CGRect
        var display: SCDisplay?
        var hiddenApps: [SCRunningApplication] = []
        /// `area` is bigger than the window, whose size may change meanwhile.
        var hasRoom = false

        func isSame(as other: Aim) -> Bool {
            area == other.area && hasRoom == other.hasRoom && display?.displayID == other.display?.displayID
                && Set(hiddenApps.map(\.processID)) == Set(other.hiddenApps.map(\.processID))
        }
    }

    let windowID: CGWindowID
    private let peer: PeerConnection
    private let onStop: @Sendable (String) -> Void
    private let queue: DispatchQueue
    /// `nil` for a whole screen.
    private let window: SCWindow?
    /// A whole Retina screen is more than a window here can show, and too much for most networks.
    private static let widestScreen: CGFloat = 2880

    private var stream: SCStream?
    private var encoder: HEVCEncoder?
    private var latest: CVPixelBuffer?
    private var isLatestSent = true
    private var isRetryScheduled = false
    private var needsKeyframe = true
    private var pixelsPerPoint = 1.0
    /// The size in pixels of pictures with room around the window.
    private var roomyPicture: (width: Int, height: Int)?
    /// The window's latest sizes. A picture is a little older than the size it is asked for with.
    private var recentSizes: [CGSize] = []
    private var latestContent: VideoFrame.Content?

    init(id: CGWindowID, window: SCWindow?, peer: PeerConnection, onStop: @escaping @Sendable (String) -> Void) {
        windowID = id
        self.peer = peer
        self.onStop = onStop
        self.window = window
        queue = DispatchQueue(label: "driftpane.window.\(id)", qos: .userInteractive)
    }

    func start(_ aim: Aim) async throws {
        let filter = filter(for: aim)
        let stream = SCStream(filter: filter, configuration: configuration(for: aim, filter), delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        let scale = Double(filter.pointPixelScale)
        queue.sync { self.stream = stream; pixelsPerPoint = scale }
        try await stream.startCapture()
    }

    func update(_ aim: Aim, changesFilter: Bool) async throws {
        guard let stream = queue.sync(execute: { stream }) else { return }
        let filter = filter(for: aim)
        if changesFilter { try await stream.updateContentFilter(filter) }
        let configuration = configuration(for: aim, filter)
        // Pictures of the earlier size still come in for a moment, so it stays known afterwards.
        if aim.hasRoom { queue.sync { roomyPicture = (configuration.width, configuration.height) } }
        try await stream.updateConfiguration(configuration)
    }

    private func filter(for aim: Aim) -> SCContentFilter {
        guard let window else { return SCContentFilter(display: aim.display!, excludingWindows: []) }
        guard let display = aim.display else { return SCContentFilter(desktopIndependentWindow: window) }
        return SCContentFilter(display: display, excludingApplications: aim.hiddenApps, exceptingWindows: [window])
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

    private func configuration(for aim: Aim, _ filter: SCContentFilter) -> SCStreamConfiguration {
        var scale = CGFloat(filter.pointPixelScale)
        if window == nil { scale = min(scale, Self.widestScreen / aim.area.width) }
        // 4:2:0 video needs even dimensions.
        func pixels(_ points: CGFloat) -> Int { max(2, Int((points * scale / 2).rounded()) * 2) }
        let configuration = SCStreamConfiguration()
        // Shows around the window when there is more room than it needs.
        configuration.backgroundColor = NSColor.windowBackgroundColor.cgColor
        configuration.width = pixels(aim.area.width)
        configuration.height = pixels(aim.area.height)
        if let display = aim.display {
            configuration.sourceRect = aim.area.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        }
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.ignoreShadowsDisplay = true
        // Keep sending the whole window when it hangs off the edge of the remote screen.
        configuration.ignoreGlobalClipSingleWindow = true
        configuration.queueDepth = 5
        return configuration
    }

    /// The video has no transparency, so the client needs the corner radius to clip its window the same way.
    func cornerRadius(size: CGSize) async -> Double? {
        guard let window else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = configuration(for: Aim(area: CGRect(origin: .zero, size: size)), filter)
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
        latestContent = content(of: buffer)
        isLatestSent = false
        sendLatest()
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        onStop(error.localizedDescription)
    }

    /// Around the window the picture is black, so the client has to know where to cut it, to the pixel.
    /// The window server only tells the size right now, so look in the picture itself.
    private func content(of buffer: CVPixelBuffer) -> VideoFrame.Content? {
        if let size = WindowInfo.frame(of: windowID)?.size { recentSizes = recentSizes.suffix(9) + [size] }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        guard let roomyPicture, roomyPicture == (width, height), !recentSizes.isEmpty,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        let luma = base.assumingMemoryBound(to: UInt8.self), rowBytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        func range(_ sizes: [CGFloat], limit: Int) -> (low: Int, high: Int) {
            func pixels(_ points: CGFloat) -> Int { min(max(Int((points * pixelsPerPoint).rounded()), 1), limit) }
            return (pixels(sizes.min() ?? 0), pixels(sizes.max() ?? 0))
        }
        let x = range(recentSizes.map(\.width), limit: width), y = range(recentSizes.map(\.height), limit: height)
        // Black is 16 in video. Away from the rounded corners.
        let parts = stride(from: 2, through: 8, by: 1)
        let right = WindowRules.edge(from: x.low, to: x.high) { column in parts.contains { luma[y.low * $0 / 10 * rowBytes + column] > 20 } }
        let bottom = WindowRules.edge(from: y.low, to: y.high) { row in parts.contains { luma[row * rowBytes + x.low * $0 / 10] > 20 } }
        return VideoFrame.Content(width: UInt32(right), height: UInt32(bottom))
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
                encoder = try HEVCEncoder(width: width, height: height) { [peer, windowID, pixelsPerPoint] parameterSets, content, data in
                    if let parameterSets {
                        peer.send(.videoFormat(windowID: windowID, parameterSets: parameterSets, pixelsPerPoint: pixelsPerPoint))
                    }
                    peer.send(.video(VideoFrame(windowID: windowID, isKeyframe: parameterSets != nil, content: content, data: data)))
                }
                needsKeyframe = true
            }
            // A resent frame needs a fresh timestamp: the encoder wants them increasing.
            let time = CMClockGetTime(CMClockGetHostTimeClock())
            try encoder?.encode(latest, content: latestContent, at: time, forceKeyframe: needsKeyframe)
            needsKeyframe = false
            isLatestSent = true
        } catch {
            onStop("\(error)")
        }
    }
}
