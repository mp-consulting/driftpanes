import AppKit
import DriftCore
import ScreenCaptureKit

/// Finds out whether a display of its own would give windows more room in this login session.
/// Run with `--args -displayTest <report file>`, `-displayTestSize 5120x1440` for another size than 2560 × 1440, and `-displayTestSharp NO`
/// for one without twice the pixels. It is made the way a client would get it (`RoomyScreen`), and taken away again.
/// With `-displayTestWindow <title>` it also moves the first window whose title contains that text there, makes it as big as that
/// display and puts it back: only point it at a scratch document. The report has sizes only, no titles and no pictures.
final class DisplayTest: NSObject, NSApplicationDelegate {
    private let report: URL
    private var lines: [String] = []

    init(report: URL) { self.report = report }

    static func run(report: URL) {
        let test = DisplayTest(report: report)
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


    private func describe(_ ids: [CGDirectDisplayID]) -> String {
        ids.map { "\($0): \(CGDisplayBounds($0)), \(CGDisplayPixelsWide($0)) × \(CGDisplayPixelsHigh($0)) points, \(CGDisplayCopyDisplayMode($0)?.pixelWidth ?? 0) pixels wide\(CGDisplayIsMain($0) != 0 ? ", main" : "")\(CGDisplayMirrorsDisplay($0) != kCGNullDirectDisplay ? ", shows the same as \(CGDisplayMirrorsDisplay($0))" : "")" }
            .joined(separator: "; ")
    }

    private func run() async {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        lines.append("macOS \(ProcessInfo.processInfo.operatingSystemVersionString), on physical screen: \(session["kCGSSessionOnConsoleKey"] ?? "unknown")")
        let before = RoomyScreen.online
        lines.append("displays before: \(describe(before))")

        var wanted = CGSize(width: 2560, height: 1440)
        if let sides = UserDefaults.standard.string(forKey: "displayTestSize")?.lowercased().split(separator: "x").compactMap({ Double($0) }), sides.count == 2 {
            wanted = CGSize(width: sides[0], height: sides[1])
        }
        let wantsSharp = UserDefaults.standard.object(forKey: "displayTestSharp") == nil || UserDefaults.standard.bool(forKey: "displayTestSharp")
        // Only what a client could get.
        guard let (size, isSharp) = ScreenMode.roomy(wanted, isSharp: wantsSharp) else {
            return lines.append("display of \(Int(wanted.width)) × \(Int(wanted.height)): no size a client could ask for")
        }
        guard await RoomyScreen.shared.make(size, isSharp: isSharp, for: self), let id = RoomyScreen.shared.id else {
            return lines.append("display of \(Int(size.width)) × \(Int(size.height)): refused")
        }
        lines.append("display of \(Int(size.width)) × \(Int(size.height)): made, real displays showing the same: \(RoomyScreen.shared.mirrored)")

        // macOS arranges it a moment later.
        try? await Task.sleep(for: .milliseconds(1500))
        lines.append("displays now: \(describe(RoomyScreen.online))")
        let screen = NSScreen.screens.first { $0.displayID == id }
        lines.append("screen for apps: \(screen.map { "frame \($0.frame), usable \($0.visibleFrame), scale \($0.backingScaleFactor)" } ?? "none")")
        lines.append("main display: \(CGMainDisplayID() == id ? "the new one" : "still \(CGMainDisplayID())")")

        await capture(id)
        if let screen { await ownWindow(on: screen) }
        if let title = UserDefaults.standard.string(forKey: "displayTestWindow") { await otherWindow(titled: title, on: id) }

        RoomyScreen.shared.remove()
        // A Mac without a display of its own takes a while to get back what it shows instead.
        var waited = 0.0
        while RoomyScreen.online.contains(id), waited < 10 {
            try? await Task.sleep(for: .milliseconds(250))
            waited += 0.25
        }
        lines.append("taken away: \(RoomyScreen.online.contains(id) ? "NOT within 10 s" : "after \(waited) s"), displays after: \(describe(RoomyScreen.online))")
    }

    private func capture(_ id: CGDirectDisplayID) async {
        guard CGPreflightScreenCaptureAccess() else { return lines.append("capture: not allowed for this app, so not tried") }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let found = content.displays.first(where: { $0.displayID == id }) else { return lines.append("capture: the display is not in ScreenCaptureKit's list") }
            let filter = SCContentFilter(display: found, excludingWindows: [])
            let configuration = SCStreamConfiguration()
            (configuration.width, configuration.height) = (found.width, found.height)
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            lines.append("capture: listed as \(found.width) × \(found.height), picture of \(image.width) × \(image.height), displays in ScreenCaptureKit's list: \(content.displays.map(\.displayID))")
        } catch {
            lines.append("capture: failed, \(error.localizedDescription)")
        }
    }

    /// A window of this app, as big as the display allows.
    private func ownWindow(on screen: NSScreen) async {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 160), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.title = "Driftpanes display test"
        window.isReleasedWhenClosed = false
        window.setFrame(screen.visibleFrame, display: true)
        window.orderFront(nil)
        try? await Task.sleep(for: .milliseconds(500))
        let listed = WindowInfo.onScreen().first { $0.id == CGWindowID(window.windowNumber) }?.frame
        lines.append("own window: asked for \(screen.visibleFrame.size), has \(window.frame.size), on that display: \(window.screen == screen), window server says \(listed.map { "\($0)" } ?? "not on screen")")
        window.close()
    }

    /// Another app's window, through Accessibility as the agent moves them.
    private func otherWindow(titled title: String, on id: CGDirectDisplayID) async {
        guard AXIsProcessTrusted() else { return lines.append("other window: Accessibility is not allowed for this app, so not tried") }
        guard let info = WindowInfo.onScreen().first(where: { $0.layer == 0 && $0.title.contains(title) }) else { return lines.append("other window: not found") }
        guard let element = Accessibility.window(pid: info.pid, frame: info.frame, title: info.title) else {
            return lines.append("other window: Accessibility shows windows: \(Accessibility.showsWindows(pid: info.pid)), this one not found there")
        }
        func frame() -> CGRect? { WindowInfo.onScreen().first { $0.id == info.id }?.frame }
        let bounds = CGDisplayBounds(id), room = CGRect(x: bounds.minX, y: bounds.minY + 40, width: bounds.width, height: bounds.height - 40)
        lines.append("other window: was \(info.frame)")
        Accessibility.set(position: room.origin, of: element)
        try? await Task.sleep(for: .milliseconds(400))
        Accessibility.set(size: room.size, of: element)
        try? await Task.sleep(for: .milliseconds(800))
        lines.append("other window: asked for \(room), has \(frame().map { "\($0)" } ?? "gone from the screen")")
        Accessibility.set(size: info.frame.size, of: element)
        Accessibility.set(position: info.frame.origin, of: element)
        try? await Task.sleep(for: .milliseconds(600))
        Accessibility.set(size: info.frame.size, of: element)
        try? await Task.sleep(for: .milliseconds(400))
        lines.append("other window: put back, has \(frame().map { "\($0)" } ?? "gone from the screen")")
    }
}
