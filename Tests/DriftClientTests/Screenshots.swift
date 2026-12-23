import AppKit
import DriftCore
import MPMenuBarKit
import SwiftUI
import Testing
@testable import DriftClient

/// Renders the README's pictures from made-up data: `DRIFTPANES_SCREENSHOTS=docs/screenshots swift test --filter Screenshots`.
/// The windows draw themselves, so this needs no Screen Recording permission.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["DRIFTPANES_SCREENSHOTS"] != nil))
struct Screenshots {
    private let folder = URL(filePath: ProcessInfo.processInfo.environment["DRIFTPANES_SCREENSHOTS"] ?? ".")

    private func capture(_ view: some View, title: String, size: NSSize?, name: String, sidebar: AppSidebar? = nil) async throws {
        _ = NSApplication.shared
        for (suffix, appearance) in [("", NSAppearance.Name.aqua), ("-dark", .darkAqua)] {
            let window = NSWindow(main: view.environment(\.controlActiveState, .key))
            window.title = title
            window.appearance = NSAppearance(named: appearance)
            window.isReleasedWhenClosed = false
            if let size { window.setContentSize(size) }
            window.center()
            window.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(700))
            let frameView = try #require(window.contentView?.superview)
            let picture = try #require(frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds))
            window.effectiveAppearance.performAsCurrentDrawingAppearance { frameView.cacheDisplay(in: frameView.bounds, to: picture) }
            let list = if let sidebar { try await draw(sidebar, height: frameView.bounds.height - 52, appearance: window.appearance) } else { NSBitmapImageRep?.none }
            window.close()
            try #require(rounded(picture, sidebar: list).representation(using: .png, properties: [:])).write(to: folder.appending(path: "\(name)\(suffix).png"))
        }
    }

    /// The window server draws the glass under a sidebar and everything on it, so it's missing from the window's picture.
    private func draw(_ sidebar: AppSidebar, height: CGFloat, appearance: NSAppearance?) async throws -> NSBitmapImageRep {
        let list = sidebar.listStyle(.inset).scrollContentBackground(.hidden).background(Color(nsColor: .windowBackgroundColor)).frame(width: 210, height: height)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 210, height: height), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        let view = NSHostingView(rootView: list)
        window.contentView = view
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(500))
        let picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        window.effectiveAppearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: picture) }
        return picture
    }

    /// The corners are cut by the window server, which this picture never went through.
    private func rounded(_ picture: NSBitmapImageRep, sidebar: NSBitmapImageRep?) throws -> NSBitmapImageRep {
        let result = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: picture.pixelsWide, pixelsHigh: picture.pixelsHigh, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        result.size = picture.size
        let bounds = NSRect(origin: .zero, size: picture.size)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: result)
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 16, yRadius: 16)
        outline.addClip()
        picture.draw(in: bounds)
        if let sidebar {
            // The strip with the window's buttons keeps them.
            let color = sidebar.colorAt(x: 2, y: sidebar.pixelsHigh - 3) ?? .gray
            color.setFill()
            NSRect(x: 0, y: bounds.height - 52, width: 210, height: 52).fill()
            NSColor.gray.withAlphaComponent(0.5).setFill()
            for index in 0..<3 { NSBezierPath(ovalIn: NSRect(x: 9 + index * 23, y: Int(bounds.height) - 23, width: 14, height: 14)).fill() }
            sidebar.draw(in: NSRect(x: 0, y: 0, width: 210, height: bounds.height - 52))
        }
        NSColor.gray.withAlphaComponent(0.45).setStroke()
        outline.stroke()
        return result
    }

    @Test func connections() async throws {
        let store = ConnectionStore(file: temporaryFile())
        for (name, route) in [
            ("Studio Mac", SavedConnection.Route.network(serviceName: "Studio Mac")),
            ("Build Server", .ssh(destination: "ci@build.example.com", port: nil)),
            ("Lab Mac mini", .address(host: "192.0.2.24", port: 47800)),
        ] { store.save(SavedConnection(name: name, route: route, code: PairingCode.random().value, color: store.unusedColor)) }
        store.agents = ["Living Room iMac"]
        try await capture(MainView(macs: Macs(store: store)), title: "Driftpanes", size: NSSize(width: 440, height: 512), name: "connections")
    }

    private func picture(_ width: Int, _ height: Int, _ draw: (NSRect) -> Void) throws -> Data {
        let picture = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: picture)
        draw(NSRect(x: 0, y: 0, width: width, height: height))
        return try #require(picture.representation(using: .png, properties: [:]))
    }

    /// A made-up window: title bar, buttons and lines of text.
    private func sampleWindow(_ window: RemoteWindow) throws -> Data {
        try picture(256, 160) { _ in drawSample(window) }
    }

    /// 256 by 160 points.
    private func drawSample(_ window: RemoteWindow) {
        let isDark = ["Terminal", "Xcode"].contains(window.app), bounds = NSRect(x: 0, y: 0, width: 256, height: 160)
        (isDark ? NSColor(white: 0.13, alpha: 1) : .white).setFill()
        bounds.fill()
        NSColor(white: isDark ? 0.22 : 0.92, alpha: 1).setFill()
        NSRect(x: 0, y: 136, width: 256, height: 24).fill()
        for (index, color) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: 9 + index * 15, y: 143, width: 10, height: 10)).fill()
        }
        let accents: [NSColor] = isDark ? [.systemTeal, .systemPink, .systemGray] : [.systemGray, .systemBlue, .systemGray]
        for line in 0..<9 {
            accents[(line + Int(window.id)) % 3].withAlphaComponent(0.55).setFill()
            let width = 60 + (line * 47 + Int(window.id) * 61) % 150
            NSBezierPath(roundedRect: NSRect(x: 16, y: 120 - line * 13, width: width, height: 5), xRadius: 2, yRadius: 2).fill()
        }
    }

    private func sampleScreen() throws -> Data {
        let windows = try [1, 5, 2].map { id in
            try #require(NSImage(data: sampleWindow(RemoteWindow(id: id, app: id == 5 ? "Xcode" : "Notes", title: "", frame: .zero))))
        }
        return try picture(512, 288) { bounds in
            NSGradient(starting: .systemIndigo, ending: .systemTeal)?.draw(in: bounds, angle: 60)
            NSColor.white.withAlphaComponent(0.6).setFill()
            NSRect(x: 0, y: 276, width: 512, height: 12).fill()
            NSBezierPath(roundedRect: NSRect(x: 156, y: 8, width: 200, height: 24), xRadius: 7, yRadius: 7).fill()
            for (window, place) in zip(windows, [NSRect(x: 30, y: 110, width: 210, height: 131), NSRect(x: 270, y: 130, width: 200, height: 125), NSRect(x: 180, y: 50, width: 190, height: 119)]) { window.draw(in: place) }
        }
    }

    @Test func windows() async throws {
        let agent = FakeAgent()
        defer { agent.stop() }
        let port = try await agent.start()
        let model = ClientModel(store: ConnectionStore(file: temporaryFile()), clipboard: Clipboard(pasteboard: .withUniqueName()))
        let macs = Macs(store: model.store)
        macs.add(model)
        model.connect(to: SavedConnection(name: "Studio Mac", route: .address(host: "127.0.0.1", port: port.rawValue), code: agent.code.value))
        try await eventually { agent.peer != nil && model.phase == .connected("Studio Mac") }
        let samples = [("Notes", "Trip to Lisbon"), ("Safari", "Apple Developer Documentation"), ("Safari", "Start Page"),
                       ("Terminal", "build — zsh"), ("Xcode", "Driftpanes — Session.swift")]
        let screen = RemoteWindow(id: RemoteWindow.screenID(0), app: "Whole Screen", title: "Studio Display", frame: CGRect(x: 0, y: 0, width: 512, height: 288))
        let windows = [screen] + samples.enumerated().map { index, sample in
            RemoteWindow(id: UInt32(index + 1), app: sample.0, title: sample.1, frame: CGRect(x: 0, y: 0, width: 500, height: 320))
        }
        agent.peer?.send(.status(AgentStatus(name: "Studio Mac", canCapture: true, canControl: true)))
        agent.peer?.send(.windows(windows))
        for (app, path) in [("Notes", "/System/Applications/Notes.app"), ("Safari", "/Applications/Safari.app"),
                            ("Terminal", "/System/Applications/Utilities/Terminal.app"), ("Xcode", "/Applications/Xcode.app")] {
            let icon = NSWorkspace.shared.icon(forFile: URL(filePath: path).resolvingSymlinksInPath().path)
            agent.peer?.send(.appIcon(app: app, png: try picture(64, 64) { icon.draw(in: $0) }))
        }
        for window in windows { agent.peer?.send(.thumbnail(windowID: window.id, jpeg: try window.isScreen ? sampleScreen() : sampleWindow(window))) }
        try await eventually { model.windows.count == windows.count && model.thumbnails.count == windows.count && model.icons.count == 4 }
        for window in [windows[2], windows[5]] { model.toggle(window) }
        for controller in model.controllers.values { controller.window.orderOut(nil) }
        let server = FakeAgent()
        defer { server.stop() }
        let serverPort = try await server.start()
        macs.connect(to: SavedConnection(name: "Build Server", route: .address(host: "127.0.0.1", port: serverPort.rawValue), code: server.code.value, color: .orange))
        let second = try #require(macs.shown)
        try await eventually { server.peer != nil && second.isConnected }
        server.peer?.send(.status(AgentStatus(name: "Build Server", canCapture: true, canControl: true)))
        server.peer?.send(.windows([RemoteWindow(id: 1, app: "Terminal", title: "logs", frame: CGRect(x: 0, y: 0, width: 500, height: 320)),
                                    RemoteWindow(id: 2, app: "Xcode", title: "Driftpanes", frame: CGRect(x: 0, y: 0, width: 500, height: 320))]))
        for (app, path) in [("Terminal", "/System/Applications/Utilities/Terminal.app"), ("Xcode", "/Applications/Xcode.app")] {
            let icon = NSWorkspace.shared.icon(forFile: URL(filePath: path).resolvingSymlinksInPath().path)
            server.peer?.send(.appIcon(app: app, png: try picture(64, 64) { icon.draw(in: $0) }))
        }
        try await eventually { second.windows.count == 2 && second.icons.count == 2 }
        macs.show(model)
        try await capture(MainView(macs: macs), title: "Driftpanes", size: NSSize(width: 860, height: 640), name: "windows", sidebar: AppSidebar(macs: macs))
        let apps = ["Calculator", "Calendar", "Dictionary", "Mail", "Maps", "Notes", "Photos", "Preview", "Reminders", "TextEdit"]
        agent.peer?.send(.apps(apps.map { InstalledApp(id: $0, name: $0, isInDock: ["Calendar", "Mail", "Maps", "Notes", "Photos", "Reminders"].contains($0)) }))
        for app in apps {
            let icon = NSWorkspace.shared.icon(forFile: "/System/Applications/\(app).app")
            agent.peer?.send(.launcherIcon(appID: app, png: try picture(64, 64) { icon.draw(in: $0) }))
        }
        try await eventually { model.appIcons.count == apps.count }
        try await capture(LauncherView(model: model), title: "Open App", size: nil, name: "launcher")

        for window in [windows[1], windows[2]] {
            model.setFloating(window, true)
            model.controllers[window.id]?.window.orderOut(nil)
            model.controllers[window.id]?.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        }
        macs.saveWindows(as: "Release day")
        let list = SwitcherList(macs: macs, front: nil), size = CGSize(width: SwitcherView.width, height: SwitcherView.height(rows: 6))
        for (query, name) in [("", "switcher"), ("re", "switcher-search")] {
            list.query = query
            let view = SwitcherView(list: list) { _ in }.background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 16, style: .continuous))
            try await captureBare(NSHostingView(rootView: view), size: size, name: name)
        }
        macs.disconnectAll()
    }

    /// Without a window's frame. A material behind it is the window server's, so give it a plain color.
    private func captureBare(_ view: NSView, size: CGSize, name: String) async throws {
        for (suffix, appearance) in [("", NSAppearance.Name.aqua), ("-dark", .darkAqua)] {
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            window.contentView = view
            window.orderFrontRegardless()
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(700))
            let picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            window.effectiveAppearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: picture) }
            try #require(picture.representation(using: .png, properties: [:])).write(to: folder.appending(path: "\(name)\(suffix).png"))
        }
    }

    private func dockStrip() throws -> NSView {
        let strip = DockStrip(reveal: {}, open: { _ in })
        strip.use(name: "Studio Mac", color: .blue)
        let apps = [("Safari", "/Applications/Safari.app", true), ("Mail", "/System/Applications/Mail.app", true), ("Notes", "/System/Applications/Notes.app", true),
                    ("Calendar", "/System/Applications/Calendar.app", false), ("Photos", "/System/Applications/Photos.app", false), ("Music", "/System/Applications/Music.app", false)]
        strip.show(apps.map { InstalledApp(id: $0.0, name: $0.0, isRunning: $0.2, isInDock: true) })
        for (name, path, _) in apps { strip.setIcon(NSWorkspace.shared.icon(forFile: URL(filePath: path).resolvingSymlinksInPath().path), for: name) }
        let panel = try #require(NSApp.windows.first { $0.accessibilityLabel() == "Dock of Studio Mac" })
        return try #require(panel.contentView)
    }

    /// Drawn by the app itself where it can be: the halos and the other Mac's Dock. The desktop and what is in the windows is made up.
    @Test func desktop() async throws {
        _ = NSApplication.shared
        let size = CGSize(width: 1000, height: 600), scale = 2
        let dock = try dockStrip()
        try await Task.sleep(for: .milliseconds(300))
        for (suffix, appearance) in [("", NSAppearance.Name.aqua), ("-dark", .darkAqua)] {
            let look = try #require(NSAppearance(named: appearance)), isDark = !suffix.isEmpty
            let result = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            result.size = size
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            let graphics = try #require(NSGraphicsContext(bitmapImageRep: result))
            NSGraphicsContext.current = graphics
            let bounds = NSRect(origin: .zero, size: size)
            NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14).addClip()
            NSGradient(starting: isDark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.93, alpha: 1), ending: isDark ? NSColor(white: 0.09, alpha: 1) : NSColor(white: 0.82, alpha: 1))?.draw(in: bounds, angle: -90)
            NSColor(white: isDark ? 0 : 1, alpha: 0.45).setFill()
            NSRect(x: 0, y: size.height - 26, width: size.width, height: 26).fill()
            var x: CGFloat = 18
            for (index, text) in ["\u{F8FF}", "Safari", "File", "Edit", "View", "History", "Bookmarks", "Window", "Help"].enumerated() {
                let title = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: index == 1 ? .bold : .regular), .foregroundColor: isDark ? NSColor.white : .black])
                title.draw(at: CGPoint(x: x, y: size.height - 21))
                x += title.size().width + 18
            }
            // From back to front. No color for the one of this Mac.
            for (id, app, color, frame) in [
                (2, "Notes", nil, CGRect(x: 70, y: 235, width: 400, height: 250)), (5, "Terminal", .orange, CGRect(x: 560, y: 300, width: 368, height: 230)),
                (1, "Notes", .blue, CGRect(x: 640, y: 92, width: 304, height: 190)), (3, "Safari", .blue, CGRect(x: 300, y: 130, width: 416, height: 260)),
            ] as [(UInt32, String, ConnectionColor?, CGRect)] {
                let outline = NSBezierPath(roundedRect: frame, xRadius: 12, yRadius: 12)
                NSGraphicsContext.saveGraphicsState()
                let shadow = NSShadow()
                (shadow.shadowColor, shadow.shadowBlurRadius, shadow.shadowOffset) = (.black.withAlphaComponent(0.35), 40, CGSize(width: 0, height: -16))
                shadow.set()
                NSColor.white.setFill()
                outline.fill()
                NSGraphicsContext.restoreGraphicsState()
                if let color {
                    let halo = WindowHalo(isBehind: false)
                    halo.appearance = look
                    (halo.style, halo.radius, halo.isFocused) = (HaloStyle(color: color), 12, id == 3)
                    halo.surround(frame, on: nil)
                    let glow = try #require(halo.contentView), picture = try #require(glow.bitmapImageRepForCachingDisplay(in: glow.bounds))
                    look.performAsCurrentDrawingAppearance { glow.cacheDisplay(in: glow.bounds, to: picture) }
                    picture.draw(in: halo.frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                    halo.close()
                }
                NSGraphicsContext.saveGraphicsState()
                outline.addClip()
                let place = NSAffineTransform()
                place.translateX(by: frame.minX, yBy: frame.minY)
                place.scale(by: frame.width / 256)
                place.concat()
                drawSample(RemoteWindow(id: id, app: app, title: "", frame: .zero))
                NSGraphicsContext.restoreGraphicsState()
            }
            let strip = try #require(dock.bitmapImageRepForCachingDisplay(in: dock.bounds))
            dock.cacheDisplay(in: dock.bounds, to: strip)
            strip.draw(in: NSRect(x: (size.width - dock.bounds.width) / 2, y: 14, width: dock.bounds.width, height: dock.bounds.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            try #require(result.representation(using: .png, properties: [:])).write(to: folder.appending(path: "desktop\(suffix).png"))
        }
    }

    @Test func activity() async throws {
        let log = ActivityLog()
        let day = Calendar.current.startOfDay(for: .now)
        func add(_ kind: ActivityEvent.Kind, _ text: String, _ mac: String?, _ minutes: Double) { log.add(kind, text, mac: mac, at: day.addingTimeInterval(minutes * 60)) }
        add(.connection, "Connected through SSH", "Build Server", -400)
        add(.window, "Showed a window of Terminal", "Build Server", -398)
        add(.problem, "Lost the connection. No answer.", "Build Server", -310)
        add(.connection, "Connected", "Studio Mac", 1)
        add(.pairing, "Paired", "Studio Mac", 1.5)
        add(.window, "Showed a window of Notes", "Studio Mac", 2)
        add(.files, "Sent 3 items", "Studio Mac", 4)
        add(.screen, "Locked", "Studio Mac", 9)
        add(.screen, "Unlocked", "Studio Mac", 10)
        try await capture(ActivityView(log: log), title: "Activity", size: NSSize(width: 760, height: 540), name: "activity")
    }

    @Test func settings() async throws {
        let group = MenuBarGroup(member: MenuBarMember(id: "test", name: "Test", symbol: "macwindow", order: 0, actions: []), onOpen: { _ in })
        try await capture(SettingsView(updater: Updater(), group: group, checkNow: {}, showConnections: {}), title: "Driftpanes Settings", size: nil, name: "settings")
    }

    @Test func editor() async throws {
        let code = try #require(PairingCode("DRFT2PANE3SAMPLE4CDE")).value
        let sample = SavedConnection(name: "Build Server", route: .ssh(destination: "ci@build.example.com", port: nil), code: code)
        try await capture(ConnectionEditor(draft: ConnectionDraft(sample)) { _ in }, title: "Edit Connection", size: nil, name: "editor")
    }
}
