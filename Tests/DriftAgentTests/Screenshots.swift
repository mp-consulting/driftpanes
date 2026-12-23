import AppKit
import DriftCore
import MPMenuBarKit
import SwiftUI
import Testing
@testable import DriftAgent

/// The agent's part of the README's pictures, made like the client's.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["DRIFTPANES_SCREENSHOTS"] != nil))
struct Screenshots {
    @Test func settings() async throws {
        _ = NSApplication.shared
        let output = URL(filePath: ProcessInfo.processInfo.environment["DRIFTPANES_SCREENSHOTS"] ?? "."), folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Never started, so nothing listens.
        let server = AgentServer(directory: folder, port: Service.defaultPort, isAnnounced: false)
        let group = MenuBarGroup(member: MenuBarMember(id: "test", name: "Test", symbol: "macwindow", order: 0, actions: []), onOpen: { _ in })
        let access = AgentSettingsView.Access(capture: true, control: true, isControlLimited: false, folders: false)
        for (suffix, appearance) in [("", NSAppearance.Name.aqua), ("-dark", .darkAqua)] {
            let view = NSHostingView(rootView: AgentSettingsView(server: server, group: group, currentAccess: { access }))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 480, height: 640), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            window.title = "Driftpanes Agent Settings"
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            window.contentView = view
            window.orderFrontRegardless()
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(900))
            let frame = try #require(view.superview), bounds = frame.bounds
            let picture = try #require(frame.bitmapImageRepForCachingDisplay(in: bounds))
            window.effectiveAppearance.performAsCurrentDrawingAppearance { frame.cacheDisplay(in: bounds, to: picture) }
            // The window server cuts the corners, which this picture never went through.
            let result = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: picture.pixelsWide, pixelsHigh: picture.pixelsHigh, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            result.size = bounds.size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: result)
            let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 16, yRadius: 16)
            outline.addClip()
            picture.draw(in: bounds)
            NSColor.gray.withAlphaComponent(0.45).setStroke()
            outline.stroke()
            NSGraphicsContext.restoreGraphicsState()
            try #require(result.representation(using: .png, properties: [:])).write(to: output.appending(path: "agent\(suffix).png"))
        }
    }
}
