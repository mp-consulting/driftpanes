import AppKit
import DriftCore
import ScreenCaptureKit

/// Finds out which ways of capturing a window give a picture of it in this login session, and which give black.
/// Run with `--args -captureTest <report file>`. It takes one still picture of every ordinary window on screen each way and
/// only counts how much of it isn't black. The report has apps' bundle IDs, frames and those numbers: no titles and no pictures.
final class CaptureTest: NSObject, NSApplicationDelegate {
    private let report: URL
    private var lines: [String] = []

    init(report: URL) { self.report = report }

    static func run(report: URL) {
        let test = CaptureTest(report: report)
        let app = NSApplication.shared
        app.delegate = test
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(test) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            await run()
            try? lines.joined(separator: "\n").appending("\n").write(to: report, atomically: true, encoding: .utf8)
            NSApp.terminate(nil)
        }
    }

    private func run() async {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        lines.append("macOS \(ProcessInfo.processInfo.operatingSystemVersionString), on physical screen: \(session["kCGSSessionOnConsoleKey"] ?? "unknown")")
        guard CGPreflightScreenCaptureAccess() else { return lines.append("capture: not allowed for this app, so not tried") }
        let content: SCShareableContent
        do { content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) } catch {
            return lines.append("listing failed: \(error.localizedDescription)")
        }
        lines.append("displays: \(content.displays.map { "\($0.displayID) \($0.frame)" }.joined(separator: "; ")), apps: \(content.applications.count)")

        func name(_ pid: pid_t) -> String { NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "pid \(pid)" }
        lines.append("on screen, front to back:")
        for window in WindowInfo.onScreen().prefix(60) {
            let listed = content.windows.first { $0.windowID == window.id }
            let isApp = content.applications.contains { $0.processID == window.pid }
            lines.append("  \(window.id) \(name(window.pid)) layer \(window.layer) alpha \(window.alpha) \(window.frame)\(listed == nil ? ", not capturable" : "")\(isApp ? "" : ", not among the apps")")
        }

        let windows = content.windows.filter { $0.isOnScreen && $0.windowLayer == 0 && $0.frame.width >= 300 && $0.frame.height >= 200 }
        for window in windows.prefix(16) {
            let frame = window.frame
            var results = ["alone \(await drawn(SCContentFilter(desktopIndependentWindow: window), size: frame.size, source: nil))"]
            if let display = content.displays.first(where: { $0.frame.contains(frame) }) {
                let source = frame.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
                let others = content.windows.filter { $0.windowID != window.windowID }
                let otherApps = content.applications.filter { $0.processID != window.owningApplication?.processID }
                let ways: [(String, SCContentFilter)] = [
                    ("display without the apps, except it", SCContentFilter(display: display, excludingApplications: content.applications, exceptingWindows: [window])),
                    ("display without the other apps", SCContentFilter(display: display, excludingApplications: otherApps, exceptingWindows: [])),
                    ("display without the other windows", SCContentFilter(display: display, excludingWindows: others)),
                    ("display with only it", SCContentFilter(display: display, including: [window])),
                ]
                for (way, filter) in ways { results.append("\(way) \(await drawn(filter, size: frame.size, source: source))") }
            } else {
                results.append("on no display entirely")
            }
            lines.append("\(window.windowID) \(window.owningApplication?.bundleIdentifier ?? "no app") \(frame): " + results.joined(separator: ", "))
        }
    }

    /// How much of the picture isn't black, in percent.
    private func drawn(_ filter: SCContentFilter, size: CGSize, source: CGRect?) async -> String {
        let configuration = SCStreamConfiguration()
        let scale = min(1, 480 / size.width)
        configuration.width = max(2, Int(size.width * scale))
        configuration.height = max(2, Int(size.height * scale))
        if let source { configuration.sourceRect = source }
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.ignoreShadowsDisplay = true
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        do {
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
            let isRead = pixels.withUnsafeMutableBytes { bytes in
                guard let context = CGContext(data: bytes.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                return true
            }
            guard isRead else { return "unreadable" }
            let bright = stride(from: 0, to: pixels.count, by: 4).count { max(pixels[$0], pixels[$0 + 1], pixels[$0 + 2]) > 24 }
            return "\(bright * 100 / max(1, image.width * image.height)) %"
        } catch {
            return "failed (\(error.localizedDescription))"
        }
    }
}
