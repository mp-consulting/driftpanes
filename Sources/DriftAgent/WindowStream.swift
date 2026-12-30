import AppKit
import CoreMedia
import DriftCore
import ScreenCaptureKit

/// In points.
nonisolated struct WindowShape: Sendable, Equatable {
    var cornerRadius: Double
    var rim = 0.0
    /// Captured by itself, it comes with the window it is attached to.
    var isAttached = false
}

/// The video of one window. Tests have one that captures nothing.
nonisolated protocol WindowStreaming: AnyObject, Sendable {
    func start(_ aim: WindowStream.Aim) async throws
    func update(_ aim: WindowStream.Aim, changesFilter: Bool) async throws
    func use(_ quality: StreamQuality, for aim: WindowStream.Aim) async throws
    /// `findsRim` looks for a see-through one. Otherwise it's the aim's margin.
    func shape(for aim: WindowStream.Aim, findsRim: Bool) async -> WindowShape?
    /// Whether the latest picture is black all over. `nil` when that can't be told: none yet, or one that has black in it anyway.
    var isBlack: Bool? { get }
    /// Whether the window shows anything when it is captured by itself.
    func isDrawnAlone() async -> Bool?
    func requestKeyframe()
    func stop()
}

/// Captures one window, encodes it and sends it.
///
/// Unchecked Sendable: all mutable state is only touched on `queue`.
nonisolated final class WindowStream: NSObject, WindowStreaming, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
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
        /// The invisible rim of a menu. It's captured too, but its corners are further in.
        var margin: CGFloat = 0
        /// With whatever is behind the window: a menu is see-through, and would be dark on black.
        var hasBackground = false

        /// The window alone on black, cut out of the display.
        var isCutOut: Bool { display != nil && !hasBackground }

        func isSame(as other: Aim) -> Bool {
            area == other.area && hasRoom == other.hasRoom && hasBackground == other.hasBackground && display?.displayID == other.display?.displayID
                && Set(hiddenApps.map(\.processID)) == Set(other.hiddenApps.map(\.processID))
        }
    }

    let windowID: CGWindowID
    /// Captures that are ending. macOS goes on with them when the app is gone before it hears about it, which slows down
    /// every later capture on that Mac.
    private static let ending = DispatchGroup()
    private let peer: PeerConnection
    private let onStop: @Sendable (String) -> Void
    private let queue: DispatchQueue
    private var isStarted = false
    /// `nil` for a whole screen.
    private let window: SCWindow?
    /// A whole Retina screen is more than a window here can show, and too much for most networks.
    private static let widestScreen: CGFloat = 2880

    private var quality: StreamQuality
    private var stream: SCStream?
    private var encoder: HEVCEncoder?
    private var latest: CVPixelBuffer?
    private var isLatestSent = true
    private var isRetryScheduled = false
    /// Sends the latest picture again while nothing changes: each time the encoder makes it sharper, for a few KB.
    private var sharpening: DispatchWorkItem?
    private var sharpeningsLeft = 0
    private var needsKeyframe = true
    private var mediaWay = 0
    private var pixelsPerPoint = 1.0
    /// The size in pixels of pictures with room around the window.
    private var roomyPicture: (width: Int, height: Int)?
    /// The window's latest sizes. A picture is a little older than the size it is asked for with.
    private var recentSizes: [CGSize] = []
    private var latestContent: VideoFrame.Content?
    private var hold = PictureHold()
    /// The latest picture left out. It's sent after all if the window stays like that.
    private var held: CVPixelBuffer?
    /// Cut out of the display, where a window that is missing leaves black.
    private var isCutOut = false
    private var isLatestBlack: Bool?

    init(id: CGWindowID, window: SCWindow?, quality: StreamQuality, peer: PeerConnection, onStop: @escaping @Sendable (String) -> Void) {
        windowID = id
        self.peer = peer
        self.onStop = onStop
        self.window = window
        self.quality = quality
        queue = DispatchQueue(label: "driftpane.window.\(id)", qos: .userInteractive)
    }

    func start(_ aim: Aim) async throws {
        let filter = filter(for: aim)
        let stream = SCStream(filter: filter, configuration: configuration(for: aim, filter), delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        let scale = Double(filter.pointPixelScale)
        queue.sync { self.stream = stream; pixelsPerPoint = scale; isCutOut = aim.isCutOut }
        try await stream.startCapture()
        queue.sync { isStarted = true }
    }

    func update(_ aim: Aim, changesFilter: Bool) async throws {
        guard let stream = queue.sync(execute: { stream }) else { return }
        let filter = filter(for: aim)
        if changesFilter { try await stream.updateContentFilter(filter) }
        let configuration = configuration(for: aim, filter)
        // Pictures of the earlier size still come in for a moment, so it stays known afterwards.
        if aim.hasRoom { queue.sync { roomyPicture = (configuration.width, configuration.height) } }
        try await stream.updateConfiguration(configuration)
        queue.sync { isCutOut = aim.isCutOut }
    }

    func use(_ quality: StreamQuality, for aim: Aim) async throws {
        queue.sync {
            self.quality = quality
            encoder?.quality = quality
        }
        try await update(aim, changesFilter: false)
    }

    private func filter(for aim: Aim) -> SCContentFilter {
        guard let window else { return SCContentFilter(display: aim.display!, excludingApplications: aim.hiddenApps, exceptingWindows: []) }
        guard let display = aim.display else { return SCContentFilter(desktopIndependentWindow: window) }
        return SCContentFilter(display: display, excludingApplications: aim.hiddenApps, exceptingWindows: aim.hasBackground ? [] : [window])
    }

    func stop() {
        let stream = queue.sync {
            defer { self.stream = nil; encoder = nil; latest = nil; held = nil }
            return self.stream
        }
        guard let stream else { return }
        Self.ending.enter()
        stream.stopCapture { _ in Self.ending.leave() }
    }

    static func waitUntilEnded(seconds: Int) { _ = ending.wait(timeout: .now() + .seconds(seconds)) }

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
        configuration.setBackground(NSColor.windowBackgroundColor.cgColor)
        configuration.width = pixels(aim.area.width)
        configuration.height = pixels(aim.area.height)
        if let display = aim.display {
            var area = aim.area
            // As many points as pixels, which the client knows of (`WindowRules.keepsSize`). A whole screen is made smaller anyway.
            if window != nil { (configuration.width, configuration.height, area) = WindowRules.evenCapture(of: aim.area, scale: scale, on: display.frame) }
            configuration.sourceRect = area.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        }
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(queue.sync { quality.framesPerSecond }))
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.ignoreShadowsDisplay = true
        // Keep sending the whole window when it hangs off the edge of the remote screen.
        configuration.ignoreGlobalClipSingleWindow = true
        configuration.queueDepth = 5
        return configuration
    }

    /// The video has no transparency, so the client needs the corner radius to clip its window the same way, and the see-through rim to cut it off.
    func shape(for aim: Aim, findsRim: Bool) async -> WindowShape? {
        guard window != nil else { return nil }
        let filter = filter(for: aim)
        let configuration = configuration(for: aim, filter)
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.setBackground(.clear)
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) else { return nil }
        let scale = Double(filter.pointPixelScale), width = image.width
        var rim = Int((aim.margin * scale).rounded())
        if rim > 0, aim.display == nil, let pixels = Self.pixels(of: image),
           WindowRules.isRimDrawn(width: width, height: image.height, rim: rim, alpha: { pixels[($1 * width + $0) * 4 + 3] }) {
            return WindowShape(cornerRadius: 0, isAttached: true)
        }
        if findsRim {
            guard let pixels = Self.pixels(of: image) else { return nil }
            rim = WindowRules.seeThroughRim(width: width, height: image.height) { pixels[($1 * width + $0) * 4 + 3] }
        }
        guard let row = image.cropping(to: CGRect(x: rim, y: rim, width: width - 2 * rim, height: 1)), let pixels = Self.pixels(of: row) else { return nil }
        let starts = stride(from: 0, to: pixels.count, by: 4)
        let alpha = aim.display == nil ? starts.map { pixels[$0 + 3] }
            : WindowRules.alpha(ofRowOnBlack: starts.map { max(pixels[$0], pixels[$0 + 1], pixels[$0 + 2]) })
        return WindowShape(cornerRadius: Double(WindowRules.cornerRadius(topRowAlpha: alpha)) / scale, rim: Double(rim) / scale)
    }

    private static func pixels(of image: CGImage) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let isDrawn = pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                          bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        return isDrawn ? pixels : nil
    }

    // MARK: SCStream callbacks (output arrives on `queue`)

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]]
        guard let status = attachments?.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue,
              let buffer = sample.imageBuffer else { return }
        take(buffer)
    }

    private func take(_ buffer: CVPixelBuffer) {
        guard !isLeaving(buffer) else {
            if held == nil {
                queue.asyncAfter(deadline: .now() + PictureHold.limit) { [weak self] in
                    guard let self, let held else { return }
                    self.held = nil
                    if stream != nil { take(held) }
                }
            }
            held = buffer
            return
        }
        held = nil
        latest = buffer
        isLatestBlack = isRoomy(buffer) ? nil : isBlack(buffer)
        latestContent = content(of: buffer)
        isLatestSent = false
        sharpeningsLeft = 8
        sendLatest()
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        // One that never started throws, and may be tried again.
        if queue.sync(execute: { isStarted }) { onStop(error.localizedDescription) }
    }

    /// Whether the picture shows the window on its way into the Dock.
    private func isLeaving(_ buffer: CVPixelBuffer) -> Bool {
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let inset = min(8, width / 4, height / 4)
        guard window != nil, !isRoomy(buffer), let drawn = withLuma(of: buffer, { luma, rowBytes in
            PictureHold.probes.map { probe in
                let x = inset + Int(probe.x * Double(width - 1 - 2 * inset)), y = inset + Int(probe.y * Double(height - 1 - 2 * inset))
                return luma[y * rowBytes + x] > 17
            }
        }) else { return false }
        return hold.holds(drawn: drawn, isOnScreen: WindowInfo.isOnScreen(windowID), at: ProcessInfo.processInfo.systemUptime)
    }

    var isBlack: Bool? { queue.sync { window != nil && isCutOut ? isLatestBlack : nil } }

    /// Black is 16 in video.
    private func isBlack(_ buffer: CVPixelBuffer) -> Bool? {
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        return withLuma(of: buffer) { luma, rowBytes in
            !stride(from: 1, to: 24, by: 1).contains { y in stride(from: 1, to: 24, by: 1).contains { x in luma[height * y / 24 * rowBytes + width * x / 24] > 20 } }
        }
    }

    func isDrawnAlone() async -> Bool? {
        guard let window, window.frame.width >= 1, window.frame.height >= 1 else { return nil }
        let configuration = SCStreamConfiguration()
        let scale = min(1, 240 / window.frame.width)
        configuration.width = max(2, Int(window.frame.width * scale))
        configuration.height = max(2, Int(window.frame.height * scale))
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        // Glass on black is as dark as in the picture it is compared with.
        configuration.setBackground(.black)
        let filter = SCContentFilter(desktopIndependentWindow: window)
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration), let pixels = Self.pixels(of: image) else { return nil }
        let bright = stride(from: 0, to: pixels.count, by: 4).count { max(pixels[$0], pixels[$0 + 1], pixels[$0 + 2]) > 40 }
        // More than a few stray pixels.
        return bright * 50 > image.width * image.height
    }

    /// With room around the window there is black in every picture.
    private func isRoomy(_ buffer: CVPixelBuffer) -> Bool {
        guard let roomyPicture else { return false }
        return roomyPicture == (CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer))
    }

    /// The picture's brightness, row by row.
    private func withLuma<T>(of buffer: CVPixelBuffer, _ body: (_ luma: UnsafePointer<UInt8>, _ rowBytes: Int) -> T) -> T? {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        return body(base.assumingMemoryBound(to: UInt8.self), CVPixelBufferGetBytesPerRowOfPlane(buffer, 0))
    }

    /// Around the window the picture is black, so the client has to know where to cut it, to the pixel.
    /// The window server only tells the size right now, so look in the picture itself.
    private func content(of buffer: CVPixelBuffer) -> VideoFrame.Content? {
        if let size = WindowInfo.frame(of: windowID)?.size { recentSizes = recentSizes.suffix(9) + [size] }
        guard isRoomy(buffer), !recentSizes.isEmpty else { return nil }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        func range(_ sizes: [CGFloat], limit: Int) -> (low: Int, high: Int) {
            func pixels(_ points: CGFloat) -> Int { min(max(Int((points * pixelsPerPoint).rounded()), 1), limit) }
            return (pixels(sizes.min() ?? 0), pixels(sizes.max() ?? 0))
        }
        let x = range(recentSizes.map(\.width), limit: width), y = range(recentSizes.map(\.height), limit: height)
        // Black is 16 in video. Away from the rounded corners.
        let parts = stride(from: 2, through: 8, by: 1)
        return withLuma(of: buffer) { luma, rowBytes in
            let right = WindowRules.edge(from: x.low, to: x.high) { column in parts.contains { luma[y.low * $0 / 10 * rowBytes + column] > 20 } }
            let bottom = WindowRules.edge(from: y.low, to: y.high) { row in parts.contains { luma[row * rowBytes + x.low * $0 / 10] > 20 } }
            return VideoFrame.Content(width: UInt32(right), height: UInt32(bottom))
        }
    }

    /// Skips before encoding, never after: dropping an encoded frame would corrupt the ones that follow.
    /// The newest frame is kept and retried, because a window that stops moving sends no more frames.
    private func sendLatest() {
        guard let latest, !isLatestSent else { return }
        guard peer.takesVideo(quality) else {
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
                encoder = try HEVCEncoder(width: width, height: height, quality: quality) { [peer, windowID, pixelsPerPoint] parameterSets, content, data in
                    let format = parameterSets.map { Packet.message(.agent(.videoFormat(windowID: windowID, parameterSets: $0, pixelsPerPoint: pixelsPerPoint))) }
                    peer.sendMedia([format, .video(VideoFrame(windowID: windowID, isKeyframe: format != nil, content: content, data: data))].compactMap { $0 })
                }
                needsKeyframe = true
            }
            // What is still under way the other way may arrive too late to build on.
            let way = peer.mediaWay
            if way != mediaWay { (mediaWay, needsKeyframe) = (way, true) }
            // A resent frame needs a fresh timestamp: the encoder wants them increasing.
            let time = CMClockGetTime(CMClockGetHostTimeClock())
            try encoder?.encode(latest, content: latestContent, at: time, forceKeyframe: needsKeyframe)
            needsKeyframe = false
            isLatestSent = true
            sharpenLater()
        } catch {
            onStop("\(error)")
        }
    }

    private func sharpenLater() {
        sharpening?.cancel()
        guard sharpeningsLeft > 0 else { return }
        let next = DispatchWorkItem { [weak self] in
            guard let self else { return }
            sharpeningsLeft -= 1
            isLatestSent = false
            sendLatest()
        }
        sharpening = next
        queue.asyncAfter(deadline: .now() + .milliseconds(150), execute: next)
    }
}
