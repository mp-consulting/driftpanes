import AppKit
import DriftCore
import ScreenCaptureKit

/// Small pictures for the client's window list.
enum Thumbnail {
    /// `rim` is what is cut off all around.
    static func capture(_ window: SCWindow, rim: CGFloat, width: Int) async -> Data? {
        await capture(SCContentFilter(desktopIndependentWindow: window), size: WindowRules.trimmed(window.frame, by: rim).size, rim: rim, width: width)
    }

    static func capture(_ display: SCDisplay, without apps: [SCRunningApplication], width: Int) async -> Data? {
        await capture(SCContentFilter(display: display, excludingApplications: apps, exceptingWindows: []), size: display.frame.size, width: width)
    }

    /// At full size, to read what's on the lock screen.
    static func picture(of display: SCDisplay, without apps: [SCRunningApplication]) async -> CGImage? {
        let filter = SCContentFilter(display: display, excludingApplications: apps, exceptingWindows: [])
        let configuration = SCStreamConfiguration()
        configuration.width = Int(display.frame.width * CGFloat(filter.pointPixelScale))
        configuration.height = Int(display.frame.height * CGFloat(filter.pointPixelScale))
        configuration.showsCursor = false
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }

    private static func capture(_ filter: SCContentFilter, size: CGSize, rim: CGFloat = 0, width: Int) async -> Data? {
        let maximumSize = CGSize(width: CGFloat(width), height: CGFloat(width) * ThumbnailSize.ratio)
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(maximumSize.width / size.width, maximumSize.height / size.height, 1)
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int((size.width + 2 * rim) * scale))
        configuration.height = max(1, Int((size.height + 2 * rim) * scale))
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.ignoreGlobalClipSingleWindow = true
        // JPEG has no transparency, and glass would turn black.
        if rim > 0 { configuration.backgroundColor = NSColor.windowBackgroundColor.cgColor }
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) else { return nil }
        let seen = CGRect(x: 0, y: 0, width: image.width, height: image.height).insetBy(dx: rim * scale, dy: rim * scale)
        guard let image = rim > 0 ? image.cropping(to: seen) : image else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.6])
    }

    static func icon(pid: pid_t) -> Data? { NSRunningApplication(processIdentifier: pid)?.icon.flatMap { icon($0, pixels: 256) } }

    static func icon(_ icon: NSImage, pixels: Int) -> Data? {
        guard let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: picture)
        icon.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        return picture.representation(using: .png, properties: [:])
    }
}
