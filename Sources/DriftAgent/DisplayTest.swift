import AppKit
import DriftCore
import ScreenCaptureKit

/// A display that exists only in this app, so windows can be bigger than the real screen. macOS has no public way to make one:
/// these are the classes its own tools use, found by name, so every step may fail on another version.
final class VirtualDisplay {
    private let display: NSObject
    let id: CGDirectDisplayID

    /// `size` in points. Sharp ones have twice the pixels. `nil` if macOS doesn't have the classes or refuses.
    init?(size: CGSize, isSharp: Bool, name: String = "Driftpanes") {
        guard let descriptorClass = NSClassFromString("CGVirtualDisplayDescriptor") as? NSObject.Type,
              let displayClass = NSClassFromString("CGVirtualDisplay") as? NSObject.Type,
              let settingsClass = NSClassFromString("CGVirtualDisplaySettings") as? NSObject.Type,
              let modeClass = NSClassFromString("CGVirtualDisplayMode") as? NSObject.Type else { return nil }
        let width = UInt32(size.width), height = UInt32(size.height), factor: UInt32 = isSharp ? 2 : 1
        let descriptor = descriptorClass.init()
        let setters = ["setName:", "setMaxPixelsWide:", "setMaxPixelsHigh:", "setSizeInMillimeters:", "setProductID:", "setVendorID:", "setSerialNum:", "setQueue:"]
        guard setters.allSatisfy({ descriptor.responds(to: NSSelectorFromString($0)) }) else { return nil }
        descriptor.setValue(name, forKey: "name")
        descriptor.setValue(width * factor, forKey: "maxPixelsWide")
        descriptor.setValue(height * factor, forKey: "maxPixelsHigh")
        // About 110 points to the inch, like a desktop display.
        descriptor.setValue(NSValue(size: CGSize(width: size.width * 25.4 / 110, height: size.height * 25.4 / 110)), forKey: "sizeInMillimeters")
        descriptor.setValue(UInt32(0x4450), forKey: "productID")
        descriptor.setValue(UInt32(0x4D50), forKey: "vendorID")
        descriptor.setValue(UInt32(1), forKey: "serialNum")
        descriptor.setValue(DispatchQueue.main, forKey: "queue")

        let create = NSSelectorFromString("initWithDescriptor:"), makeMode = NSSelectorFromString("initWithWidth:height:refreshRate:")
        let apply = NSSelectorFromString("applySettings:")
        guard displayClass.instancesRespond(to: create), displayClass.instancesRespond(to: apply), modeClass.instancesRespond(to: makeMode),
              settingsClass.instancesRespond(to: NSSelectorFromString("setModes:")), settingsClass.instancesRespond(to: NSSelectorFromString("setHiDPI:")),
              let allocated = displayClass.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject,
              let display = allocated.perform(create, with: descriptor)?.takeRetainedValue() as? NSObject,
              let modeObject = modeClass.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject,
              let method = class_getInstanceMethod(modeClass, makeMode) else { return nil }
        typealias MakeMode = @convention(c) (AnyObject, Selector, UInt32, UInt32, Double) -> AnyObject?
        let mode = unsafeBitCast(method_getImplementation(method), to: MakeMode.self)(modeObject, makeMode, width, height, 60)
        guard let mode else { return nil }
        let settings = settingsClass.init()
        settings.setValue(isSharp ? UInt32(1) : UInt32(0), forKey: "hiDPI")
        settings.setValue([mode], forKey: "modes")
        guard let applyMethod = class_getInstanceMethod(displayClass, apply) else { return nil }
        typealias Apply = @convention(c) (AnyObject, Selector, AnyObject) -> Bool
        guard unsafeBitCast(method_getImplementation(applyMethod), to: Apply.self)(display, apply, settings),
              let id = display.value(forKey: "displayID") as? UInt32, id != 0 else { return nil }
        (self.display, self.id) = (display, id)
    }
}

/// Finds out whether a display of its own would give windows more room in this login session.
/// Run with `--args -displayTest <report file>`, and `-displayTestSize 5120x1440` for another size than 2560 × 1440.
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

    private var displays: [CGDirectDisplayID] {
        var count: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetOnlineDisplayList(count, &ids, &count)
        return Array(ids.prefix(Int(count)))
    }

    private func describe(_ ids: [CGDirectDisplayID]) -> String {
        ids.map { "\($0): \(CGDisplayBounds($0)), \(CGDisplayPixelsWide($0)) × \(CGDisplayPixelsHigh($0)) points, \(CGDisplayCopyDisplayMode($0)?.pixelWidth ?? 0) pixels wide\(CGDisplayIsMain($0) != 0 ? ", main" : "")" }
            .joined(separator: "; ")
    }

    private func run() async {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        lines.append("macOS \(ProcessInfo.processInfo.operatingSystemVersionString), on physical screen: \(session["kCGSSessionOnConsoleKey"] ?? "unknown")")
        let before = displays
        lines.append("displays before: \(describe(before))")

        var size = CGSize(width: 2560, height: 1440)
        if let wanted = UserDefaults.standard.string(forKey: "displayTestSize")?.lowercased().split(separator: "x").compactMap({ Double($0) }), wanted.count == 2,
           wanted.allSatisfy({ $0 >= 640 && $0 <= 8192 }) {
            size = CGSize(width: wanted[0], height: wanted[1])
        }
        var display = VirtualDisplay(size: size, isSharp: true)
        lines.append("sharp display of \(Int(size.width)) × \(Int(size.height)): \(display == nil ? "refused" : "made")")
        if display == nil {
            display = VirtualDisplay(size: size, isSharp: false)
            lines.append("plain display: \(display == nil ? "refused" : "made")")
        }
        guard let display else { return }

        // macOS arranges it a moment later.
        for _ in 0..<30 where !displays.contains(display.id) || NSScreen.screens.count <= before.count { try? await Task.sleep(for: .milliseconds(100)) }
        try? await Task.sleep(for: .milliseconds(500))
        lines.append("listed: \(displays.contains(display.id)), displays now: \(describe(displays))")
        let screen = NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display.id }
        lines.append("screen for apps: \(screen.map { "frame \($0.frame), usable \($0.visibleFrame), scale \($0.backingScaleFactor)" } ?? "none")")
        lines.append("main display still \(CGMainDisplayID() == before.first { CGDisplayIsMain($0) != 0 } ? "the same" : "ANOTHER ONE")")

        await capture(display.id)
        if let screen { await ownWindow(on: screen) }
        if let title = UserDefaults.standard.string(forKey: "displayTestWindow") { await otherWindow(titled: title, on: display.id) }

        // Letting go of it takes it away.
        withExtendedLifetime(display) {}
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
            lines.append("capture: listed as \(found.width) × \(found.height), picture of \(image.width) × \(image.height)")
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
