import AppKit
import ScreenCaptureKit

/// Small pictures for the client's window list.
enum Thumbnail {
    /// Twice the size the client shows, for Retina screens.
    private static let maximumSize = CGSize(width: 256, height: 160)

    static func capture(_ window: SCWindow) async -> Data? {
        let size = window.frame.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(maximumSize.width / size.width, maximumSize.height / size.height, 1)
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int(size.width * scale))
        configuration.height = max(1, Int(size.height * scale))
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.ignoreGlobalClipSingleWindow = true
        guard let image = try? await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration) else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.6])
    }

    static func icon(pid: pid_t) -> Data? {
        guard let icon = NSRunningApplication(processIdentifier: pid)?.icon,
              let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 4,
                                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: picture)
        icon.draw(in: NSRect(x: 0, y: 0, width: 64, height: 64))
        return picture.representation(using: .png, properties: [:])
    }
}
