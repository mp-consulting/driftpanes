import AppKit
import DriftCore
import SwiftUI
import Testing
@testable import DriftClient

/// Renders the README's pictures from made-up data: `DRIFTPANE_SCREENSHOTS=docs/screenshots swift test --filter Screenshots`.
/// The windows draw themselves, so this needs no Screen Recording permission.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["DRIFTPANE_SCREENSHOTS"] != nil))
struct Screenshots {
    private let folder = URL(filePath: ProcessInfo.processInfo.environment["DRIFTPANE_SCREENSHOTS"] ?? ".")

    private func capture(_ view: some View, title: String, size: NSSize?, name: String) async throws {
        _ = NSApplication.shared
        for (suffix, appearance) in [("", NSAppearance.Name.aqua), ("-dark", .darkAqua)] {
            let window = NSWindow(contentViewController: NSHostingController(rootView: view.environment(\.controlActiveState, .key)))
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
            window.close()
            try #require(rounded(picture).representation(using: .png, properties: [:])).write(to: folder.appending(path: "\(name)\(suffix).png"))
        }
    }

    /// The corners are cut by the window server, which this picture never went through.
    private func rounded(_ picture: NSBitmapImageRep) throws -> NSBitmapImageRep {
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
        NSColor.gray.withAlphaComponent(0.45).setStroke()
        outline.stroke()
        return result
    }

    @Test func connections() async throws {
        let model = ClientModel(file: temporaryFile())
        for (name, route) in [
            ("Studio Mac", SavedConnection.Route.network(serviceName: "Studio Mac")),
            ("Build Server", .ssh(destination: "ci@build.example.com", port: nil)),
            ("Lab Mac mini", .address(host: "192.0.2.24", port: 47800)),
        ] { model.save(SavedConnection(name: name, route: route, code: PairingCode.random().value)) }
        model.agents = ["Living Room iMac"]
        try await capture(MainView(model: model), title: "Driftpane", size: NSSize(width: 420, height: 460), name: "connections")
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
        let isDark = ["Terminal", "Xcode"].contains(window.app)
        return try picture(256, 160) { bounds in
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
    }

    @Test func windows() async throws {
        let agent = FakeAgent()
        defer { agent.stop() }
        let port = try await agent.start()
        let model = ClientModel(file: temporaryFile(), clipboard: Clipboard(pasteboard: .withUniqueName()))
        model.connect(to: SavedConnection(name: "Studio Mac", route: .address(host: "127.0.0.1", port: port.rawValue), code: agent.code.value))
        try await eventually { agent.peer != nil && model.phase == .connected("Studio Mac") }
        let samples = [("Notes", "Trip to Lisbon"), ("Safari", "Apple Developer Documentation"), ("Safari", "Start Page"),
                       ("Terminal", "build — zsh"), ("Xcode", "Driftpane — Session.swift")]
        let windows = samples.enumerated().map { index, sample in
            RemoteWindow(id: UInt32(index + 1), app: sample.0, title: sample.1, frame: CGRect(x: 0, y: 0, width: 500, height: 320))
        }
        agent.peer?.send(.status(AgentStatus(name: "Studio Mac", canCapture: true, canControl: true)))
        agent.peer?.send(.windows(windows))
        for (app, path) in [("Notes", "/System/Applications/Notes.app"), ("Safari", "/Applications/Safari.app"),
                            ("Terminal", "/System/Applications/Utilities/Terminal.app"), ("Xcode", "/Applications/Xcode.app")] {
            let icon = NSWorkspace.shared.icon(forFile: URL(filePath: path).resolvingSymlinksInPath().path)
            agent.peer?.send(.appIcon(app: app, png: try picture(64, 64) { icon.draw(in: $0) }))
        }
        for window in windows { agent.peer?.send(.thumbnail(windowID: window.id, jpeg: try sampleWindow(window))) }
        try await eventually { model.windows.count == windows.count && model.thumbnails.count == windows.count && model.icons.count == 4 }
        for window in [windows[1], windows[4]] { model.toggle(window) }
        for controller in model.controllers.values { controller.window.orderOut(nil) }
        try await capture(MainView(model: model), title: "Driftpane", size: NSSize(width: 420, height: 640), name: "windows")
        model.disconnect()
    }

    @Test func editor() async throws {
        let code = try #require(PairingCode("DRFT2PANE3SAMPLE4CDE")).value
        let sample = SavedConnection(name: "Build Server", route: .ssh(destination: "ci@build.example.com", port: nil), code: code)
        try await capture(ConnectionEditor(draft: ConnectionDraft(sample)) { _ in }, title: "Edit Connection", size: nil, name: "editor")
    }
}
